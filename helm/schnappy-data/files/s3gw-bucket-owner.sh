set -eu
# One bucket's owner: a versitygw account of role "user" - it reaches the buckets it owns and nothing else - made, or
# its secret and role set as Vault holds them, then given its bucket (made with it as owner when missing). It runs with
# the data app's sync alone: a secret rotated in Vault reaches the account at the next sync of that app - sync it by
# hand then (the clients' ExternalSecrets take the new secret within 15 minutes); an access key changed in Vault leaves
# the old account behind (delete it by hand with versitygw's admin delete-user). The admin calls sign with s3gw's root
# key, which versitygw reads from the environment (ADMIN_ACCESS_KEY, ADMIN_SECRET_KEY); each is bounded by timeout.
# versitygw's CLI takes the account's secret only as an argument: in the node's process list while a call runs.
va() { timeout 20 versitygw admin --endpoint-url "$S3_ENDPOINT" "$@"; }
users=$(va list-users)
if printf '%s\n' "$users" | awk 'NR > 2 && NF { print $1 }' | grep -qxF "$OWNER_ACCESS_KEY"; then
  va update-user --access "$OWNER_ACCESS_KEY" --secret "$OWNER_SECRET_KEY" --role user
else
  va create-user --access "$OWNER_ACCESS_KEY" --secret "$OWNER_SECRET_KEY" --role user
fi
buckets=$(va list-buckets)
held=$(printf '%s\n' "$buckets" | awk -v b="$BUCKET" 'NR > 2 && $1 == b { print "owner=" $2 }')
case "$held" in
  "") va create-bucket --bucket "$BUCKET" --owner "$OWNER_ACCESS_KEY" ;;
  # its own already: left alone - a change of owner, to the same one too, deletes the bucket's policy (its public read),
  # and this runs with every sync
  "owner=$OWNER_ACCESS_KEY") ;;
  *) va change-bucket-owner --bucket "$BUCKET" --owner "$OWNER_ACCESS_KEY" ;;
esac
echo "$BUCKET: owned by its account (role user)"
