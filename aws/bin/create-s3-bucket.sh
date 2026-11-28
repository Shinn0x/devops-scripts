#!/usr/bin/env bash
# Create a private, versioned, encrypted S3 bucket, or re-apply the settings
# to one you already own. Settings come from config/s3-bucket/*.json.
set -euo pipefail

DEFAULT_REGION="ap-southeast-1"

usage() {
  cat <<EOF
Usage: $(basename "$0") [-r REGION] BUCKET_NAME

Create an S3 bucket (or update one you already own) with:
  versioning, SSE-S3 encryption, all public access blocked,
  BucketOwnerEnforced ownership and lifecycle cleanup rules.

Options:
  -r, --region REGION   AWS region (default: \$AWS_REGION, then
                        \$AWS_DEFAULT_REGION, then $DEFAULT_REGION)
  -h, --help            Show this help

Credentials come from the AWS CLI; set AWS_PROFILE to choose a profile.

Example:
  $(basename "$0") my-terraform-state
  AWS_PROFILE=prod $(basename "$0") -r us-east-1 my-terraform-state
EOF
}

log() { echo "==> $*"; }
die() { echo "Error: $*" >&2; exit 1; }

# Follow symlinks (e.g. ~/.local/bin/create-s3-bucket.sh) back to the repo,
# so the config files are found no matter where the script is called from.
ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
CONFIG_DIR="$ROOT_DIR/config/s3-bucket"
ENCRYPTION_FILE="$CONFIG_DIR/encryption.json"
PUBLIC_ACCESS_BLOCK_FILE="$CONFIG_DIR/public-access-block.json"
OWNERSHIP_CONTROLS_FILE="$CONFIG_DIR/ownership-controls.json"
LIFECYCLE_FILE="$CONFIG_DIR/lifecycle.json"

# --- Parse arguments -------------------------------------------------------

region="${AWS_REGION:-${AWS_DEFAULT_REGION:-$DEFAULT_REGION}}"
bucket=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -r | --region)
      [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value"
      region="$2"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      usage >&2
      die "unknown option: $1"
      ;;
    *)
      [[ -z "$bucket" ]] || die "only one bucket name is allowed (got '$bucket' and '$1')"
      bucket="$1"
      shift
      ;;
  esac
done

if [[ -z "$bucket" ]]; then
  usage >&2
  die "BUCKET_NAME is required"
fi

# S3 naming rules: 3-63 chars, lowercase letters, digits, dots and hyphens,
# starting and ending with a letter or digit
if [[ ! "$bucket" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]]; then
  die "invalid bucket name '$bucket' (3-63 chars: a-z, 0-9, '.', '-'; must start and end with a letter or digit)"
fi

# --- Preflight checks (nothing in AWS is changed yet) -----------------------

command -v aws >/dev/null 2>&1 || die "aws CLI not found in PATH"

for config_file in "$ENCRYPTION_FILE" "$PUBLIC_ACCESS_BLOCK_FILE" "$OWNERSHIP_CONTROLS_FILE" "$LIFECYCLE_FILE"; do
  [[ -r "$config_file" ]] || die "config file not found or not readable: $config_file"
done

account_id="$(aws sts get-caller-identity --query Account --output text)" ||
  die "could not get AWS identity; check your credentials or AWS_PROFILE"

log "Account: $account_id | Region: $region | Bucket: $bucket"

# --- Create the bucket unless it already exists ----------------------------

if head_output="$(aws s3api head-bucket --bucket "$bucket" --region "$region" 2>&1)"; then
  log "Bucket already exists and you own it, skipping creation"
elif grep -q "(404)" <<<"$head_output"; then
  log "Creating bucket"
  create_args=(--bucket "$bucket" --region "$region")
  # us-east-1 is the default location and rejects an explicit LocationConstraint
  if [[ "$region" != "us-east-1" ]]; then
    create_args+=(--create-bucket-configuration "LocationConstraint=$region")
  fi
  aws s3api create-bucket "${create_args[@]}" >/dev/null
else
  # 403: the name belongs to another account, or you lack access
  # 301/400: the bucket exists in a different region
  echo "Error: cannot use bucket '$bucket':" >&2
  echo "$head_output" >&2
  exit 1
fi

# --- Apply settings (safe to re-run) ---------------------------------------

log "Enabling versioning"
aws s3api put-bucket-versioning \
  --bucket "$bucket" \
  --region "$region" \
  --versioning-configuration Status=Enabled

log "Enabling default encryption"
aws s3api put-bucket-encryption \
  --bucket "$bucket" \
  --region "$region" \
  --server-side-encryption-configuration "file://$ENCRYPTION_FILE"

log "Blocking public access"
aws s3api put-public-access-block \
  --bucket "$bucket" \
  --region "$region" \
  --public-access-block-configuration "file://$PUBLIC_ACCESS_BLOCK_FILE"

log "Enforcing bucket ownership (ACLs disabled)"
aws s3api put-bucket-ownership-controls \
  --bucket "$bucket" \
  --region "$region" \
  --ownership-controls "file://$OWNERSHIP_CONTROLS_FILE"

log "Applying lifecycle rules"
aws s3api put-bucket-lifecycle-configuration \
  --bucket "$bucket" \
  --region "$region" \
  --lifecycle-configuration "file://$LIFECYCLE_FILE" >/dev/null

log "Bucket ready: s3://$bucket"
