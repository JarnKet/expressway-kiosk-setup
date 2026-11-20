#!/usr/bin/env bash
# Downloads the Microsoft runtimes and the Prolific driver listed in config/prerequisites.json into one
# folder, so a kiosk can be set up from a USB stick with no internet. Copy the folder to the USB root:
# Install.cmd finds X:\expressway-prereqs by itself (or pass -PrereqPath <folder>).
#
#   tools/fetch-prereqs.sh [output-folder]        default: <kit>/expressway-prereqs
#
# Safe to run again: a file already there that passes its hash check is kept. Files with no pinned hash
# (.NET Framework 4.8, VC++ latest) are kept too; delete one to fetch it again.
# Needs bash, curl, jq, sha256sum and sha512sum (Linux, or Git Bash on Windows with jq added).
set -euo pipefail

kit="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
config="$kit/config/prerequisites.json"
out="${1:-$kit/expressway-prereqs}"

for tool in curl jq sha256sum sha512sum; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 1; }
done
[[ -f $config ]] || { echo "Not found: $config" >&2; exit 1; }
mkdir -p "$out"

# One row per file, in install order. Fields are joined with US (0x1f) so empty hashes keep their place.
rows="$(jq -r '
  def row($item; $name): [$name, $item.url, $item.fileName, ($item.sha256 // ""), ($item.sha512 // ""), ($item.arguments // "")] | join("\u001f");
  row(.netFramework.installer; .netFramework.installer.name + " (only if Windows has less than " + .netFramework.minVersion + ")"),
  row(.vcRedistX86; .vcRedistX86.name),
  row(.dotnetDesktop; .dotnetDesktop.name),
  row(.prolific.windows10; "Prolific PL2303 driver " + .prolific.windows10.version + " (Windows 10)"),
  row(.prolific.windows11; "Prolific PL2303 driver " + .prolific.windows11.version + " (Windows 11, build " + (.prolific.windows11.minBuild | tostring) + "+)")
' "$config")"

# Returns 0 when the file exists and matches every hash given.
matches() {
    local file=$1 sha256=$2 sha512=$3
    [[ -s $file ]] || return 1
    if [[ -n $sha256 && "$(sha256sum "$file" | cut -d' ' -f1)" != "${sha256,,}" ]]; then return 1; fi
    if [[ -n $sha512 && "$(sha512sum "$file" | cut -d' ' -f1)" != "${sha512,,}" ]]; then return 1; fi
    return 0
}

failed=0
files=()
manual=()
while IFS=$'\x1f' read -r name url file sha256 sha512 args <&3; do
    target="$out/$file"
    if matches "$target" "$sha256" "$sha512"; then
        echo "[keep] $file"
    else
        echo "[get ] $file  <- $url"
        part="$out/.$file.part"
        if ! curl -fL --retry 3 --retry-delay 5 -A expressway-kiosk-setup -o "$part" "$url"; then
            echo "[FAIL] download failed: $file" >&2
            rm -f "$part"; failed=1; continue
        fi
        if ! matches "$part" "$sha256" "$sha512"; then
            echo "[FAIL] hash mismatch: $file (prerequisites.json may need a new hash)" >&2
            rm -f "$part"; failed=1; continue
        fi
        mv -f "$part" "$target"
    fi
    files+=("$file")
    if [[ $file == *.cab ]]; then
        manual+=("  $file"$'\n'"      $name"$'\n'"      expand.exe -F:* $file C:\\prolific  then  pnputil /add-driver C:\\prolific\\*.inf /install")
    else
        manual+=("  $file $args"$'\n'"      $name")
    fi
done 3<<<"$rows"

if ((${#files[@]} == 0)); then echo "Nothing was downloaded." >&2; exit 1; fi
(cd "$out" && sha256sum "${files[@]}") >"$out/SHA256SUMS"

# README for the technician. CRLF and a UTF-8 BOM so old Windows 10 Notepad shows the Lao text.
{
    printf '\xef\xbb\xbf'
    sed 's/$/\r/' <<EOF
Expressway kiosk: offline prerequisites (Windows 10/11)
Downloaded $(date +%Y-%m-%d) from config/prerequisites.json (expressway-kiosk-setup).

ວິທີໃຊ້
1. ສຳເນົາໂຟນເດີ expressway-prereqs ນີ້ທັງໝົດ ໄປໄວ້ທີ່ root ຂອງ USB (ເຊັ່ນ E:\\expressway-prereqs).
2. ສຽບ USB ເຂົ້າເຄື່ອງ Kiosk ແລ້ວດັບເບິ້ນຄລິກ Install.cmd. ສະຄຣິບຈະຫາໂຟນເດີນີ້ເອງ ແລະ ບໍ່ດາວໂຫຼດຈາກອິນເຕີເນັດ.
   ຫຼື ລະບຸເອງ: Install.cmd -PrereqPath E:\\expressway-prereqs
3. ແອັບ Expressway (payload) ຍັງຕ້ອງໃຊ້ GitHub token ຫຼື Install.cmd -PayloadPath <zip>.

How to use
1. Copy this whole expressway-prereqs folder to the root of the USB stick (e.g. E:\\expressway-prereqs).
2. Plug the USB into the kiosk and run Install.cmd. It finds this folder by itself and skips the downloads.
   Or point to it: Install.cmd -PrereqPath E:\\expressway-prereqs
3. The Expressway apps (payload) still need the GitHub token, or Install.cmd -PayloadPath <zip>.

Files in install order, with the silent-install command (only needed if you install by hand):
$(printf '%s\n' "${manual[@]}")

Install.cmd picks the Prolific driver by Windows build (22000 and newer = Windows 11).
Check a file: PowerShell  Get-FileHash <file>  and compare with SHA256SUMS.
EOF
} >"$out/README.txt"

echo
echo "Folder: $out"
for f in "${files[@]}"; do
    printf '  %-45s %10s bytes  %s\n' "$f" "$(stat -c %s "$out/$f")" "$(sha256sum "$out/$f" | cut -d' ' -f1)"
done
if ((failed)); then echo "Some files failed; see [FAIL] above." >&2; exit 1; fi
echo "Done. Copy the folder to the root of the USB stick."
