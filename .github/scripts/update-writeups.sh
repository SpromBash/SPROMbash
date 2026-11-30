#!/usr/bin/env bash
# Regenera el bloque "Últimos writeups" del README a partir de SPROMbash/htb-writeups.
#
# Lista las carpetas de machines/ con la API de GitHub (gh), lee el front-matter
# de cada machines/<maquina>/README.md (title, date, tags, techniques) y escribe
# las LIMIT más recientes entre los marcadores WRITEUPS:START y WRITEUPS:END.
#
# Uso: bash .github/scripts/update-writeups.sh [README.md]
# Requiere: gh (autenticado o con GH_TOKEN), awk, sort.
set -euo pipefail

REPO="${WRITEUPS_REPO:-SPROMbash/htb-writeups}"
SITE="${WRITEUPS_SITE:-https://sprombash.github.io/htb-writeups}"
LIMIT="${LIMIT:-5}"
README="${1:-README.md}"

START='<!-- WRITEUPS:START -->'
END='<!-- WRITEUPS:END -->'

grep -qF "$START" "$README" && grep -qF "$END" "$README" || {
  echo "No encuentro los marcadores WRITEUPS en $README" >&2
  exit 1
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Lee un campo simple del front-matter ("clave: valor") y quita comillas.
field() {
  awk -v key="$1" '
    NR == 1 && $0 != "---" { exit }
    NR > 1 && $0 == "---" { exit }
    index($0, key ": ") == 1 {
      v = substr($0, length(key) + 3)
      gsub(/^["\x27]|["\x27]$/, "", v)
      print v; exit
    }' "$2"
}

# Une los elementos de la lista "tags:" con " · ".
tags() {
  awk '
    NR == 1 && $0 != "---" { exit }
    NR > 1 && $0 == "---" { exit }
    /^tags:/ { intags = 1; next }
    intags && /^[[:space:]]*-[[:space:]]+/ {
      sub(/^[[:space:]]*-[[:space:]]+/, ""); gsub(/["\x27]/, "")
      out = out (out ? ";" : "") $0; next
    }
    intags { intags = 0 }
    END { print out }' "$1"
}

# Insignia flat-square de shields.io: badge <texto> <color> [logo].
# En la URL, "-" se escribe "--", "_" se escribe "__" y los espacios "_".
badge() {
  local text="$1" color="$2" logo="${3:-}" enc
  enc="${text//%/%25}"; enc="${enc//\//%2F}"; enc="${enc//\?/%3F}"; enc="${enc//#/%23}"
  enc="${enc//-/--}"; enc="${enc//_/__}"; enc="${enc// /_}"
  local url="https://img.shields.io/badge/${enc}-${color}?style=flat-square"
  [[ -n "$logo" ]] && url+="&logo=${logo}&logoColor=white"
  printf '![%s](%s)' "$text" "$url"
}

# Quita caracteres que romperían el markdown del enlace.
clean() { tr -d '[]<>|`\r' <<<"$1"; }

: > "$tmp/rows.tsv"
while IFS= read -r name; do
  # Solo nombres de carpeta seguros para una URL.
  [[ "$name" =~ ^[a-z0-9._-]+$ ]] || { echo "Ignoro carpeta con nombre raro: $name" >&2; continue; }

  md="$tmp/$name.md"
  if ! gh api "repos/$REPO/contents/machines/$name/README.md" \
       -H "Accept: application/vnd.github.raw" > "$md" 2>/dev/null; then
    echo "Sin README en machines/$name, la salto" >&2
    continue
  fi
  sed -i 's/\r$//' "$md"

  title="$(clean "$(field title "$md")")"
  date="$(field date "$md" | tr -d '\r')"
  techniques="$(clean "$(field techniques "$md")")"
  taglist="$(clean "$(tags "$md")")"

  # Sin fecha en el front-matter: uso la del último commit de la carpeta.
  if ! [[ "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    date="$(gh api "repos/$REPO/commits?path=machines/$name&per_page=1" --jq '.[0].commit.committer.date' | cut -c1-10)"
  fi
  [[ -n "$title" ]] || title="$name"

  printf '%s\t%s\t%s\t%s\t%s\n' "$date" "$name" "$title" "$taglist" "$techniques" >> "$tmp/rows.tsv"
done < <(gh api "repos/$REPO/contents/machines" --jq '.[] | select(.type == "dir") | .name')

{
  echo "$START"
  if [[ ! -s "$tmp/rows.tsv" ]]; then
    echo "_Todavía no hay writeups publicados._"
  else
    echo "| Máquina | Sistema | Dificultad | Técnicas | Fecha |"
    echo "|:--|:--|:--|:--|:--|"
    sort -r -t $'\t' -k1,1 -k2,2 "$tmp/rows.tsv" | head -n "$LIMIT" |
    while IFS=$'\t' read -r date name title taglist techniques; do
      IFS=- read -r y m d <<<"$date"
      os="" diff="" extra=""
      IFS=';' read -ra tagarr <<<"$taglist"
      for t in "${tagarr[@]}"; do
        case "${t,,}" in
          linux|windows|freebsd|openbsd|android|other) os="$t" ;;
          "very easy"|easy) diff="$(badge "$t" 2E7D32)" ;;
          medium)           diff="$(badge "$t" B45309)" ;;
          hard)             diff="$(badge "$t" B91C1C)" ;;
          insane)           diff="$(badge "$t" 6D28D9)" ;;
          *)                extra+=" $(badge "$t" 4B5563)" ;;
        esac
      done
      oscell=""
      [[ -n "$os" ]] && oscell="$(badge "$os" 1B2A49 "$([[ ${os,,} == linux ]] && echo linux)")"
      echo "| **[$title]($SITE/$name/)**$extra | $oscell | $diff | ${techniques:-—} | $d/$m/$y |"
    done
  fi
  echo "$END"
} > "$tmp/block.md"

# Sustituye todo lo que hay entre los marcadores (incluidos) por el bloque nuevo.
awk -v start="$START" -v end="$END" -v blockfile="$tmp/block.md" '
  $0 == start { while ((getline l < blockfile) > 0) print l; skip = 1; next }
  $0 == end   { skip = 0; next }
  !skip' "$README" > "$tmp/README.new"

mv "$tmp/README.new" "$README"
echo "Bloque de writeups actualizado en $README"
