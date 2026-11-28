# AWS Scripts

Small AWS CLI helper scripts, meant to be run from anywhere through symlinks in `~/.local/bin`.

## Layout

```
aws/
├── install.sh              # symlinks bin/* into ~/.local/bin
├── bin/                    # one executable per command
│   ├── create-s3-bucket.sh
│   └── store-parameters.sh
└── config/                 # JSON settings, one folder per script
    └── s3-bucket/
        ├── encryption.json
        ├── lifecycle.json
        ├── ownership-controls.json
        └── public-access-block.json
```

Scripts find their config by following their own symlink back to this repo, so keep the repo where it is after installing (or re-run `install.sh` if you move it).

## Install

```bash
./install.sh              # links into ~/.local/bin
./install.sh ~/bin        # or any other directory on your PATH
```

To uninstall, delete the link: `rm ~/.local/bin/create-s3-bucket.sh`.

## create-s3-bucket.sh

Creates an S3 bucket, or re-applies the settings if you already own it.

```bash
create-s3-bucket.sh BUCKET_NAME
create-s3-bucket.sh -r us-east-1 BUCKET_NAME
AWS_PROFILE=prod create-s3-bucket.sh BUCKET_NAME
create-s3-bucket.sh --help
```

| Option | Default |
|---|---|
| `BUCKET_NAME` | required |
| `-r`, `--region` | `$AWS_REGION`, then `$AWS_DEFAULT_REGION`, then `ap-southeast-1` |

You need the AWS CLI with credentials that can create and configure S3 buckets.

- Safe to re-run. If you already own the bucket, it skips creation and applies the settings again.
- Stops before changing anything if the name belongs to another account or the bucket is in another region.
- Bucket names are global across all AWS accounts, so pick a unique one.

### Settings applied

| Setting | Value | Config file |
|---|---|---|
| Versioning | Enabled | (inline) |
| Encryption | SSE-S3 (AES256) | `encryption.json` |
| Public access | All blocked | `public-access-block.json` |
| Object ownership | BucketOwnerEnforced (ACLs disabled) | `ownership-controls.json` |
| Old versions | Deleted 90 days after they are replaced; the 5 newest are always kept | `lifecycle.json` |
| Incomplete uploads | Aborted after 7 days | `lifecycle.json` |
| Expired delete markers | Removed | `lifecycle.json` |

Current object versions never expire, so it works well as a Terraform state bucket.

### Check a bucket

```bash
aws s3api get-bucket-versioning --bucket BUCKET_NAME
aws s3api get-bucket-encryption --bucket BUCKET_NAME
aws s3api get-public-access-block --bucket BUCKET_NAME
aws s3api get-bucket-lifecycle-configuration --bucket BUCKET_NAME
```

## store-parameters.sh

Creates or updates SSM parameters from a file, one `key: value` per line. The key is the parameter name and the value is its value.

```text
# GitHub account
/github/username: Shinn0x
/github/account-id: 1234567
```

```bash
store-parameters.sh github.txt
store-parameters.sh -p /github github.txt          # keys without a leading / become /github/<key>
store-parameters.sh -t SecureString secrets.txt   # encrypted, values never printed
store-parameters.sh --help
```

| Option | Default |
|---|---|
| `FILE` | required |
| `-r`, `--region` | `$AWS_REGION`, then `$AWS_DEFAULT_REGION`, then `ap-southeast-1` |
| `-p`, `--prefix` | none, so every key needs a leading `/` |
| `-t`, `--type` | `String`. Use `SecureString` for secrets. |

File rules:

- The line splits on the first `:`, so values can contain colons, like ARNs and URLs.
- Spaces around the key and value are removed. Quotes around a value are optional.
- Blank lines and lines starting with `#` are skipped. A `#` after a value is part of the value.
- Keys use letters, digits, `_`, `.`, `-` and `/`. A key listed twice is an error.

How it runs:

1. Reads and checks the whole file. A mistake on any line stops it before AWS is called.
2. Reads every parameter from AWS. If any read fails, nothing is written.
3. Creates the new ones, updates the changed ones and skips the rest, then prints a count.

It refuses to save a `SecureString` parameter as `String`, so a forgotten `-t` can't turn a secret into plain text.

You need AWS credentials with `ssm:GetParameter` and `ssm:PutParameter`. `SecureString` values are encrypted with the account's default `aws/ssm` KMS key. Standard parameters are free.

Keep files with private values out of this repo.

To get a GitHub account ID: `gh api users/USERNAME --jq .id`

### Read them back

```bash
aws ssm get-parameter --name /github/account-id --query Parameter.Value --output text
aws ssm get-parameters-by-path --path /github --query 'Parameters[].[Name,Value]' --output text
aws ssm get-parameter --name /app/token --with-decryption --query Parameter.Value --output text
```

## Adding a script

1. Put the executable in `bin/` (`chmod +x`).
2. Put any JSON it needs in `config/<name>/` and resolve the path with
   `ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"`.
3. Re-run `./install.sh`.
