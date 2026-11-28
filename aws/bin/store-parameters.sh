#!/usr/bin/env bash
# Store SSM parameters from a file of "key: value" lines.
# Each key is a parameter name and each value its value. Safe to re-run.
set -euo pipefail

DEFAULT_REGION="ap-southeast-1"

usage() {
  cat <<EOF
Usage: $(basename "$0") [-r REGION] [-p PREFIX] [-t TYPE] FILE

Create or update one SSM parameter for each "key: value" line in FILE.

  # GitHub account
  /github/username: Shinn0x
  /github/account-id: 1234567

A key that starts with / is the full parameter name. Other keys need
-p PREFIX, and become PREFIX/key. Blank lines and lines starting with #
are skipped.

Options:
  -r, --region REGION   AWS region (default: \$AWS_REGION, then
                        \$AWS_DEFAULT_REGION, then $DEFAULT_REGION)
  -p, --prefix PREFIX   Path for keys without a leading /, e.g. /github
  -t, --type TYPE       String (default) or SecureString for secrets
  -h, --help            Show this help

Credentials come from the AWS CLI; set AWS_PROFILE to choose a profile.

Example:
  $(basename "$0") github.txt
  $(basename "$0") -p /github github.txt
  $(basename "$0") -t SecureString secrets.txt
EOF
}

log() { echo "==> $*"; }
die() { echo "Error: $*" >&2; exit 1; }

# Remove spaces at both ends
trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# --- Parse arguments -------------------------------------------------------

region="${AWS_REGION:-${AWS_DEFAULT_REGION:-$DEFAULT_REGION}}"
prefix=""
type="String"
file=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    -r | --region | -p | --prefix | -t | --type)
      [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value"
      case "$1" in
        -r | --region) region="$2" ;;
        -p | --prefix) prefix="$2" ;;
        -t | --type) type="$2" ;;
      esac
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
      [[ -z "$file" ]] || die "only one file is allowed (got '$file' and '$1')"
      file="$1"
      shift
      ;;
  esac
done

if [[ -z "$file" ]]; then
  usage >&2
  die "FILE is required"
fi
[[ -r "$file" ]] || die "cannot read $file"

[[ "$type" == "String" || "$type" == "SecureString" ]] ||
  die "--type must be String or SecureString (got '$type')"

# Parameter paths: start with /, no trailing /
if [[ -n "$prefix" && ! "$prefix" =~ ^(/[A-Za-z0-9_.-]+)+$ ]]; then
  die "invalid prefix '$prefix' (example: /github)"
fi

# --- Read the whole file first (nothing in AWS is changed yet) -------------

names=()
values=()
line_no=0

while IFS= read -r line || [[ -n "$line" ]]; do
  line_no=$((line_no + 1))
  line="${line%$'\r'}"
  [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue

  where="$file line $line_no"
  [[ "$line" == *:* ]] || die "$where: expected 'key: value'"

  # Split on the first colon only, so values can contain colons (ARNs, URLs)
  key="$(trim "${line%%:*}")"
  value="$(trim "${line#*:}")"

  # Optional quotes around the value
  if [[ "$value" =~ ^\"(.*)\"$ || "$value" =~ ^\'(.*)\'$ ]]; then
    value="${BASH_REMATCH[1]}"
  fi

  [[ "$key" =~ ^/?[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]] ||
    die "$where: invalid key '$key' (letters, digits, _ . - and /)"
  [[ -n "$value" ]] || die "$where: '$key' has no value"

  if [[ "$key" == /* ]]; then
    name="$key"
  elif [[ -n "$prefix" ]]; then
    name="$prefix/$key"
  else
    die "$where: '$key' needs a leading / (or pass -p PREFIX)"
  fi

  for existing in "${names[@]}"; do
    [[ "$existing" != "$name" ]] || die "$where: $name is listed twice"
  done

  names+=("$name")
  values+=("$value")
done <"$file"

((${#names[@]} > 0)) || die "no parameters found in $file"

# --- Preflight checks -------------------------------------------------------

command -v aws >/dev/null 2>&1 || die "aws CLI not found in PATH"

account_id="$(aws sts get-caller-identity --query Account --output text)" ||
  die "could not get AWS identity; check your credentials or AWS_PROFILE"

log "Account: $account_id | Region: $region | Type: $type | Parameters: ${#names[@]}"

# --- Compare with what is stored (still nothing changed) -------------------

actions=()

for name in "${names[@]}"; do
  i=${#actions[@]}
  get_args=(--name "$name" --region "$region" --query '[Parameter.Type,Parameter.Value]' --output text)
  [[ "$type" == "String" ]] || get_args+=(--with-decryption)

  if current="$(aws ssm get-parameter "${get_args[@]}" 2>&1)"; then
    current_type="${current%%$'\t'*}"
    current_value="${current#*$'\t'}"
    # A forgotten -t must not turn a secret into plain text
    if [[ "$current_type" == "SecureString" && "$type" == "String" ]]; then
      die "$name is a SecureString. Run with -t SecureString."
    fi
    if [[ "$current_type" == "$type" && "$current_value" == "${values[$i]}" ]]; then
      actions+=(unchanged)
    else
      actions+=(update)
    fi
  elif grep -q "ParameterNotFound" <<<"$current"; then
    actions+=(create)
  else
    # AccessDenied, throttling, network errors, etc. are not "missing"
    echo "Error: could not read $name:" >&2
    echo "$current" >&2
    exit 1
  fi
done

# --- Store the new and changed ones ---------------------------------------

created=0
updated=0
unchanged=0

for i in "${!names[@]}"; do
  name="${names[$i]}"
  value="${values[$i]}"

  # Never print secret values
  shown="$value"
  [[ "$type" == "String" ]] || shown="(hidden)"

  case "${actions[$i]}" in
    unchanged)
      log "$name unchanged"
      unchanged=$((unchanged + 1))
      continue
      ;;
    update)
      log "Updating $name = $shown"
      updated=$((updated + 1))
      ;;
    create)
      log "Creating $name = $shown"
      created=$((created + 1))
      ;;
  esac

  aws ssm put-parameter \
    --name "$name" \
    --value "$value" \
    --type "$type" \
    --overwrite \
    --region "$region" >/dev/null
done

log "Done: $created created, $updated updated, $unchanged unchanged"
