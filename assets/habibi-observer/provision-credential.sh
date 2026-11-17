# Invoked only by the release owner, as root, with the authorized token on stdin.
# No plaintext file, shell argument, environment variable or Nix value is used.
set -euo pipefail
if [[ $(id -u) != 0 ]]; then
  echo 'habibi-observer credential provisioning requires root' >&2
  exit 1
fi
directory=/var/lib/habibi-observer-secrets
if [[ -L "$directory" || -L "$directory/telegram_bot_token.cred" ]]; then
  echo 'refusing symlinked credential destination' >&2
  exit 1
fi
install -d -m 0700 -o root -g root "$directory"
umask 077
temporary=$(mktemp "$directory/.telegram_bot_token.XXXXXX")
trap 'rm -f "$temporary"' EXIT
systemd-creds encrypt --with-key=host --name=telegram_bot_token - "$temporary"
# Confirm that this host can decrypt the candidate before replacing ciphertext.
systemd-creds decrypt --name=telegram_bot_token "$temporary" - >/dev/null
chmod 0600 "$temporary"
sync -f "$temporary"
mv -T "$temporary" "$directory/telegram_bot_token.cred"
sync -f "$directory"
echo 'Encrypted habibi-observer credential provisioned; timer not started.'
