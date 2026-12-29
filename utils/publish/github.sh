# Sourced by utils/release.sh for --from-github: takes what GitHub built from
# HEAD, checks all of it before anything is signed, has the helper sign it and
# leaves it in $new for release.sh to upload. See docs/PUBLISHING.md.
# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154 # variables are shared with release.sh

helper=/usr/local/lib/forge-publish/helper
((testing)) || [[ -x $helper ]] ||
    die "the signing helper is not installed: run utils/publish.sh setup (or publish the old way: utils/release.sh $version)"
commit=$(git -C "$ROOT" rev-parse HEAD)
[[ -z $(git -C "$ROOT" status --porcelain -- apps packages de games) ]] ||
    echo "note: uncommitted changes are NOT in this release"
on_origin "$ROOT" "$commit" || die "commit ${commit:0:12} is not on GitHub: push it first"

new="$OUT/$version"
rm -rf "$new"
got="$new/build" send="$new/send"
mkdir -p "$new/kept" "$send" "$OUT/signatures"

echo "==> fetching what GitHub built from ${commit:0:12}"
runs=$(gh run list --repo "$REPO_NAME" --workflow release.yml --commit "$commit" --limit 30 \
    --json databaseId,status,conclusion) || die "GitHub cannot be asked for the build"
found=0
for id in $(jq -r '.[] | select(.status == "completed" and .conclusion == "success") | .databaseId' <<<"$runs"); do
    rm -rf "$got"
    ! gh run download "$id" --repo "$REPO_NAME" --name "forge-$version-$channel" --dir "$got" 2>/dev/null || { found=1; break; }
done
((found)) || die "GitHub has no finished build of Forge $version ($channel) from commit ${commit:0:12}"

echo "==> checking it"
[[ -f $got/build.json ]] || die "the build has no build.json"
(cd "$send" && gh attestation download "$got/build.json" --repo "$REPO_NAME" >/dev/null) ||
    die "GitHub has no attestation for this build"
bundle=("$send"/*.jsonl)
((${#bundle[@]} == 1)) || die "GitHub has no attestation for this build"
mv "${bundle[0]}" "$send/bundle.jsonl"
verify_attestation "$(command -v gh)" "$got/build.json" "$send/bundle.jsonl" "$REPO_NAME" "$commit" ||
    die "the attestation does not say that $WORKFLOW of $REPO_NAME built this from commit ${commit:0:12}"
check_build "$got" "$version" "$commit" "$REPO_NAME" "$channel" || die "nothing was signed"
before=""
((!have_previous)) || before="$prev/release.json"
check_fits "$got" "$before" || die "nothing was signed"
cp --reflink=auto "$got"/* "$send/"
if ((have_previous)); then
    cp "$prev/release.json" "$prev/release.json.minisig" "$prev/forge-os.db" \
        "$prev/channel-$channel.json" "$prev/channel-$channel.json.minisig" "$send/"
    fetch_kept < <(kept_files "$got/build.json" "$before")
fi
# Signatures made before are sent along, to be used again.
for f in "$got"/*.pkg.tar.zst "$new"/kept/*.pkg.tar.zst; do
    [[ $f != "$new"/kept/* ]] || cp --reflink=auto "$f" "$send/"
    kept="$OUT/signatures/$(sum "$f").sig"
    [[ ! -f $kept ]] || cp "$kept" "$send/${f##*/}.sig"
done

echo "==> signing: enter the laptop's password"
code=0
(cd "$send" && tar -cf - -- *) | pkexec "$helper" sign "$version" "$commit" "$channel" >"$new/signed.tar" || code=$?
((code != 126 && code != 127)) || die "the password was not given: nothing was signed"
((code == 0)) || die "nothing was signed"
tar -xf "$new/signed.tar" -C "$new" --no-same-owner
cp "$got"/*.pkg.tar.zst "$got/notes.txt" "$new/"
for f in "$new"/kept/*.pkg.tar.zst; do mv "$new/${f##*/}.sig" "$f.sig"; done
rm -rf "$send" "$new/signed.tar"

# What came back is checked like a computer would.
fingerprint=$(head -1 "$keyring/forge-trusted" | cut -d: -f1)
packages=("$new"/*.pkg.tar.zst "$new"/kept/*.pkg.tar.zst)
"$tool" verify "$public" "$new" "$channel" "$(jq -r .min_from "$got/build.json")" || die "what was signed does not verify"
for f in "${packages[@]}" "$new/forge-os.db"; do
    good_signature "$keyring/forge.gpg" "$fingerprint" "$f" || die "the signature of ${f##*/} does not fit the committed key"
    [[ $f != *.pkg.tar.zst ]] || cp "$f.sig" "$OUT/signatures/$(sum "$f").sig"
done
db_matches "$new/forge-os.db" "${packages[@]}" || die "nothing was uploaded"
notes="$new/notes.txt"
serial=$(jq -r .serial "$new/channel-$channel.json")
