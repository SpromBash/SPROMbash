#!/usr/bin/env bash
# Regenera las partes automáticas del README del perfil:
#
#   NOW      → assets/now/*.svg       tarjetas de "Ahora mismo" (la de HTB cuenta las máquinas)
#   WRITEUPS → assets/writeups/*.svg  una tarjeta por writeup (las LIMIT más recientes)
#   ROADMAP  → assets/roadmap.svg     línea de tiempo de certificaciones (data/roadmap.yml)
#
# Los writeups salen del front-matter de machines/<maquina>/README.md del repo
# htb-writeups (title, date, tags, techniques), leído con la API de GitHub (gh).
# Los SVG los escribe este script: no hay servicios externos de imágenes.
# Cada bloque del README va entre <!-- NOMBRE:START --> y <!-- NOMBRE:END -->.
#
# Uso: bash .github/scripts/update-profile.sh [README.md]
# Requiere: gh (autenticado o con GH_TOKEN), awk, sort.
set -euo pipefail
export LC_ALL=C.UTF-8   # ${#texto} cuenta caracteres, no bytes

REPO="${WRITEUPS_REPO:-SpromBash/htb-writeups}"
SITE="${WRITEUPS_SITE:-https://sprombash.github.io/htb-writeups}"
LIMIT="${LIMIT:-6}"
README="${1:-README.md}"
ROADMAP_DATA="${ROADMAP_DATA:-data/roadmap.yml}"
ASSETS="assets"
TECH_MAX=48   # caracteres de técnicas por tarjeta (monoespaciada 13 px ≈ 375 px)

# Textos fijos de "Ahora mismo". Sin cifras de progreso inventadas.
EJPT_LINE1="Junior Penetration Tester"
EJPT_LINE2="Examen previsto: inicios de 2027"
EJPT_ALT="eJPT: en curso, examen previsto a inicios de 2027"
HACK4U_LINE1="Curso de Introducción"
HACK4U_LINE2="al Hacking"
HACK4U_ALT="Hack4u: curso de Introducción al Hacking, en curso"

# Paleta: fondo propio azul tinta, así se lee igual en tema claro y oscuro.
BG="#1B2A49"; PANEL="#22355C"; BORDER="#34497A"
TEXT="#FFFFFF"; MUTED="#B4C6EA"; ACCENT="#9DB8E8"
AMBER="#B45309"; ORANGE="#F59E0B"; ORANGE_TEXT="#FBBF5A"
GREEN="#2E7D32"; GREEN_NODE="#2EA043"; GREEN_TEXT="#6EDB8A"
RED="#B91C1C"; PURPLE="#6D28D9"; GREY="#8A9BC0"
SANS="-apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, 'Liberation Sans', sans-serif"
MONO="ui-monospace, SFMono-Regular, 'Cascadia Mono', Consolas, 'DejaVu Sans Mono', 'Liberation Mono', monospace"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# ───────────────────────── utilidades ─────────────────────────

# Escapa texto para XML/HTML.
esc() {
  local s="$1"
  s="${s//&/&amp;}"; s="${s//</&lt;}"; s="${s//>/&gt;}"; s="${s//\"/&quot;}"
  printf '%s' "$s"
}

# Quita caracteres que no queremos en el README ni en los SVG.
clean() { tr -d '[]<>|`\r' <<<"$1"; }

# Recorta a N caracteres por un límite de palabra y añade "…".
trunc() {
  local s="$1" n="$2"
  (( ${#s} <= n )) && { printf '%s' "$s"; return; }
  s="${s:0:n-1}"
  [[ "$s" == *" "* ]] && s="${s% *}"
  s="${s%" ·"}"; s="${s%" "}"
  printf '%s…' "$s"
}

# Anchura aproximada de una píldora con texto en mayúsculas de 12 px.
pill_width() { echo $(( ${#1} * 8 + 26 )); }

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

# Une los elementos de la lista "tags:" con ";".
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

# Sustituye lo que hay entre <!-- NOMBRE:START --> y <!-- NOMBRE:END --> (incluidos).
replace_block() {
  local name="$1" blockfile="$2"
  local start="<!-- $name:START -->" end="<!-- $name:END -->"
  grep -qxF "$start" "$README" && grep -qxF "$end" "$README" || {
    echo "No encuentro los marcadores $name en $README" >&2; exit 1; }
  { echo "$start"; cat "$blockfile"; echo "$end"; } > "$tmp/block.full"
  awk -v start="$start" -v end="$end" -v blockfile="$tmp/block.full" '
    $0 == start { while ((getline l < blockfile) > 0) print l; skip = 1; next }
    $0 == end   { skip = 0; next }
    !skip' "$README" > "$tmp/README.new"
  mv "$tmp/README.new" "$README"
}

svg_open() {  # svg_open <ancho> <alto> <título> <descripción>
  cat <<SVG
<svg xmlns="http://www.w3.org/2000/svg" width="$1" height="$2" viewBox="0 0 $1 $2" role="img" aria-labelledby="t d">
  <title id="t">$(esc "$3")</title>
  <desc id="d">$(esc "$4")</desc>
  <rect x="0.5" y="0.5" width="$(( $1 - 1 ))" height="$(( $2 - 1 ))" rx="14" fill="$BG" stroke="$BORDER"/>
SVG
}

# ───────────────────────── datos de los writeups ─────────────────────────

: > "$tmp/rows.tsv"
while IFS= read -r name; do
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
  if ! [[ "$date" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    date="$(gh api "repos/$REPO/commits?path=machines/$name&per_page=1" --jq '.[0].commit.committer.date' | cut -c1-10)"
  fi
  [[ -n "$title" ]] || title="$name"
  printf '%s\t%s\t%s\t%s\t%s\n' "$date" "$name" "$title" "$taglist" "$techniques" >> "$tmp/rows.tsv"
done < <(gh api "repos/$REPO/contents/machines" --jq '.[] | select(.type == "dir") | .name')

total="$(wc -l < "$tmp/rows.tsv" | tr -d ' ')"

# ───────────────────────── tarjetas de writeups ─────────────────────────

os_icon() {  # icono sencillo dibujado a mano (sin logos de terceros)
  case "${1,,}" in
    windows) cat <<SVG
  <g fill="$ACCENT"><rect x="24" y="25" width="7.5" height="7.5"/><rect x="33" y="25" width="7.5" height="7.5"/><rect x="24" y="34" width="7.5" height="7.5"/><rect x="33" y="34" width="7.5" height="7.5"/></g>
SVG
    ;;
    *) cat <<SVG
  <rect x="24" y="25" width="18" height="16" rx="3" fill="none" stroke="$ACCENT" stroke-width="1.6"/>
  <text x="27" y="37" font-family="$MONO" font-size="9" font-weight="700" fill="$ACCENT">&gt;_</text>
SVG
    ;;
  esac
}

writeup_card() {  # writeup_card <archivo> <título> <so> <dificultad> <tipo> <fecha> <técnicas>
  local out="$1" title="$2" os="$3" diff="$4" kind="$5" date="$6" tech="$7"
  local color label w
  case "${diff,,}" in
    "very easy"|easy) color="$GREEN" ;;
    medium)           color="$AMBER" ;;
    hard)             color="$RED" ;;
    insane)           color="$PURPLE" ;;
    *)                color="$GREY" ;;
  esac
  label="${diff^^}"; [[ -n "$label" ]] || label="SIN DIFICULTAD"
  w="$(pill_width "$label")"
  {
    svg_open 440 200 "$title" "$title: ${os:-?}, ${diff:-?}, $kind. $tech. Publicado el $date."
    os_icon "$os"
    cat <<SVG
  <text x="52" y="38" font-family="$MONO" font-size="13" fill="$MUTED">$(esc "${os:-Otro}")</text>
  <rect x="$(( 416 - w ))" y="21" width="$w" height="24" rx="12" fill="$color"/>
  <text x="$(( 416 - w / 2 ))" y="37" text-anchor="middle" font-family="$SANS" font-size="12" font-weight="700" letter-spacing=".5" fill="$TEXT">$(esc "$label")</text>
  <text x="24" y="96" font-family="$SANS" font-size="32" font-weight="700" fill="$TEXT">$(esc "$(trunc "$title" 18)")</text>
  <text x="24" y="124" font-family="$MONO" font-size="13" fill="$MUTED">$(esc "$kind") · $(esc "$date")</text>
  <line x1="24" y1="146" x2="416" y2="146" stroke="$BORDER"/>
  <text x="24" y="175" font-family="$MONO" font-size="13" fill="$ACCENT">$(esc "$(trunc "$tech" "$TECH_MAX")")</text>
  <text x="416" y="175" text-anchor="end" font-family="$SANS" font-size="16" font-weight="700" fill="$ACCENT">↗</text>
</svg>
SVG
  } > "$out"
}

mkdir -p "$tmp/writeups"
: > "$tmp/writeups.html"
i=0
while IFS=$'\t' read -r date name title taglist techniques; do
  IFS=- read -r y m d <<<"$date"
  os="" diff="" kind="Retired"
  IFS=';' read -ra tagarr <<<"$taglist"
  for t in "${tagarr[@]}"; do
    case "${t,,}" in
      linux|windows|freebsd|openbsd|android|other) os="$t" ;;
      "very easy"|easy|medium|hard|insane)         diff="$t" ;;
      "starting point")                            kind="Starting Point" ;;
    esac
  done
  # Hasta 4 técnicas completas que quepan en TECH_MAX caracteres; si sobran, " · …".
  tech="" n=0
  IFS=$'\x1f' read -ra items <<<"${techniques// · /$'\x1f'}"
  for (( k = 0; k < ${#items[@]} && n < 4; k++ )); do
    cand="${tech:+$tech · }${items[$k]}"
    last=$(( k == ${#items[@]} - 1 ))
    # La última que entra puede ocupar todo; las demás dejan sitio para " · …".
    if [[ -n "$tech" ]] && (( ${#cand} > TECH_MAX - (last ? 0 : 4) )); then break; fi
    tech="$cand"; n=$(( n + 1 ))
  done
  (( n < ${#items[@]} )) && [[ -n "$tech" ]] && tech+=" · …"

  writeup_card "$tmp/writeups/$name.svg" "$title" "$os" "$diff" "$kind" "$d/$m/$y" "$tech"

  alt="$title — ${os:-?}, ${diff:-?}, $kind: ${techniques:-sin técnicas} ($d/$m/$y)"
  (( i > 0 && i % 2 == 0 )) && echo '  <br>' >> "$tmp/writeups.html"
  printf '  <a href="%s/%s/"><img src="assets/writeups/%s.svg" width="48%%" alt="%s"></a>\n' \
    "$SITE" "$name" "$name" "$(esc "$alt")" >> "$tmp/writeups.html"
  i=$(( i + 1 ))
done < <(sort -r -t $'\t' -k1,1 -k2,2 "$tmp/rows.tsv" | head -n "$LIMIT")

{
  if (( i == 0 )); then
    echo '<p align="center"><i>Todavía no hay writeups publicados.</i></p>'
  else
    echo '<p align="center">'; cat "$tmp/writeups.html"; echo '</p>'
  fi
} > "$tmp/block.writeups"

# ───────────────────────── tarjetas de "Ahora mismo" ─────────────────────────

now_icon() {  # iconos dibujados a mano dentro de un círculo centrado en (44,46)
  echo "  <circle cx=\"44\" cy=\"46\" r=\"22\" fill=\"$PANEL\" stroke=\"$BORDER\"/>"
  case "$1" in
    medal) cat <<SVG
  <g fill="none" stroke="$ACCENT" stroke-width="2" stroke-linejoin="round"><path d="M38 52 L35 62 L40 59 L43 63 L44 54"/><path d="M50 52 L53 62 L48 59 L45 63 L44 54"/><circle cx="44" cy="42" r="9"/></g>
  <circle cx="44" cy="42" r="3.5" fill="$ACCENT"/>
SVG
    ;;
    terminal) cat <<SVG
  <rect x="31" y="35" width="26" height="22" rx="4" fill="none" stroke="$ACCENT" stroke-width="2"/>
  <path d="M36 42 L40 46 L36 50" fill="none" stroke="$ACCENT" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>
  <line x1="43" y1="50" x2="51" y2="50" stroke="$ACCENT" stroke-width="2" stroke-linecap="round"/>
SVG
    ;;
    cube) cat <<SVG
  <g fill="none" stroke="$ACCENT" stroke-width="2" stroke-linejoin="round"><path d="M44 32 L56 39 L56 53 L44 60 L32 53 L32 39 Z"/><path d="M32 39 L44 46 L56 39 M44 46 L44 60"/></g>
SVG
    ;;
  esac
}

now_card() {  # now_card <archivo> <icono> <título> <línea1> <línea2> <estado> <descripción>
  local out="$1" icon="$2" title="$3" l1="$4" l2="$5" status="$6" desc="$7"
  local label="${status^^}" w
  w="$(pill_width "$label")"; w=$(( w + 12 ))
  {
    svg_open 290 220 "$title" "$desc"
    now_icon "$icon"
    cat <<SVG
  <text x="24" y="104" font-family="$SANS" font-size="22" font-weight="700" fill="$TEXT">$(esc "$title")</text>
  <text x="24" y="132" font-family="$SANS" font-size="14" fill="$MUTED">$l1</text>
  <text x="24" y="153" font-family="$SANS" font-size="14" fill="$MUTED">$l2</text>
  <rect x="24" y="174" width="$w" height="26" rx="13" fill="$AMBER"/>
  <circle cx="38" cy="187" r="3.5" fill="$TEXT"/>
  <text x="48" y="191.5" font-family="$SANS" font-size="12" font-weight="700" letter-spacing=".5" fill="$TEXT">$(esc "$label")</text>
</svg>
SVG
  } > "$out"
}

mkdir -p "$tmp/now"
if (( total == 1 )); then machines="máquina documentada"; else machines="máquinas documentadas"; fi
now_card "$tmp/now/ejpt.svg" medal "eJPT" "$(esc "$EJPT_LINE1")" "$(esc "$EJPT_LINE2")" "En curso" "$EJPT_ALT"
now_card "$tmp/now/hack4u.svg" terminal "Hack4u" "$(esc "$HACK4U_LINE1")" "$(esc "$HACK4U_LINE2")" "En curso" "$HACK4U_ALT"
now_card "$tmp/now/htb.svg" cube "Hack The Box" \
  "<tspan font-weight=\"700\" fill=\"$TEXT\">$total</tspan> $machines" "Starting Point" "Practicando" \
  "Hack The Box: practicando, $total $machines en Starting Point"

cat > "$tmp/block.now" <<HTML
<p align="center">
  <img src="assets/now/ejpt.svg" width="32%" alt="$(esc "$EJPT_ALT")">
  <img src="assets/now/hack4u.svg" width="32%" alt="$(esc "$HACK4U_ALT")">
  <img src="assets/now/htb.svg" width="32%" alt="Hack The Box: practicando, $total $machines en Starting Point">
</p>
HTML

# ───────────────────────── línea de tiempo de certificaciones ─────────────────────────

[[ -f "$ROADMAP_DATA" ]] || { echo "Falta $ROADMAP_DATA" >&2; exit 1; }
awk '
  function flush() { if (n != "") print n "\t" a "\t" e; n = a = e = "" }
  function val(s) { sub(/^[^:]*:[[:space:]]*/, "", s); gsub(/["\x27\r]/, "", s); sub(/[[:space:]]+$/, "", s); return s }
  /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
  /^-[[:space:]]+nombre:/ { flush(); n = val($0); next }
  /^[[:space:]]+anio:/    { a = val($0); next }
  /^[[:space:]]+estado:/  { e = val($0); next }
  END { flush() }' "$ROADMAP_DATA" > "$tmp/roadmap.tsv"

[[ -s "$tmp/roadmap.tsv" ]] || { echo "$ROADMAP_DATA está vacío o mal formado" >&2; exit 1; }
while IFS=$'\t' read -r n a e; do
  [[ -n "$n" && -n "$a" ]] || { echo "Entrada incompleta en $ROADMAP_DATA: '$n'" >&2; exit 1; }
  case "$e" in en_curso|objetivo|obtenida) ;; *) echo "Estado no válido para $n: '$e'" >&2; exit 1 ;; esac
done < "$tmp/roadmap.tsv"

# Columnas por año, en el orden en que aparecen en el archivo.
mapfile -t years < <(cut -f2 "$tmp/roadmap.tsv" | awk '!seen[$0]++')
cols=${#years[@]}
maxstack="$(cut -f2 "$tmp/roadmap.tsv" | sort | uniq -c | awk '$1 > m { m = $1 } END { print m }')"
W=840; PAD=40; LINE_Y=78
colw=$(( (W - 2 * PAD) / cols ))
H=$(( 112 + maxstack * 60 + 14 ))

rank() { case "$1" in obtenida) echo 2 ;; en_curso) echo 1 ;; *) echo 0 ;; esac; }

# Hasta dónde llega el tramo sólido: última columna con algo en curso u obtenido.
progress_x=$PAD
for c in "${!years[@]}"; do
  cx=$(( PAD + colw * c + colw / 2 ))
  if awk -F'\t' -v y="${years[$c]}" '$2 == y && $3 != "objetivo" { f = 1 } END { exit !f }' "$tmp/roadmap.tsv"; then
    progress_x=$cx
  fi
done

alt_parts=()
{
  svg_open "$W" "$H" "Hoja de ruta de certificaciones" "__ALT__"
  echo "  <line x1=\"$PAD\" y1=\"$LINE_Y\" x2=\"$(( W - PAD ))\" y2=\"$LINE_Y\" stroke=\"$BORDER\" stroke-width=\"2\" stroke-dasharray=\"6 6\"/>"
  (( progress_x > PAD )) && echo "  <line x1=\"$PAD\" y1=\"$LINE_Y\" x2=\"$progress_x\" y2=\"$LINE_Y\" stroke=\"$ORANGE\" stroke-width=\"3\" stroke-linecap=\"round\"/>"

  for c in "${!years[@]}"; do
    year="${years[$c]}"
    cx=$(( PAD + colw * c + colw / 2 ))
    echo "  <text x=\"$cx\" y=\"48\" text-anchor=\"middle\" font-family=\"$MONO\" font-size=\"15\" font-weight=\"700\" fill=\"$MUTED\">$(esc "$year")</text>"

    best=0; k=0; names=()
    while IFS=$'\t' read -r n a e; do
      [[ "$a" == "$year" ]] || continue
      r="$(rank "$e")"; (( r > best )) && best=$r
      case "$e" in
        obtenida) stroke="$GREEN_NODE"; stext="OBTENIDA ✓"; scol="$GREEN_TEXT"; alt_state="obtenida" ;;
        en_curso) stroke="$ORANGE";     stext="EN CURSO";   scol="$ORANGE_TEXT"; alt_state="en curso" ;;
        *)        stroke="$BORDER";     stext="OBJETIVO";   scol="$MUTED";       alt_state="objetivo" ;;
      esac
      by=$(( 112 + k * 60 ))
      cat <<SVG
  <rect x="$(( cx - 70 ))" y="$by" width="140" height="50" rx="10" fill="$PANEL" stroke="$stroke" stroke-width="1.5"/>
  <text x="$cx" y="$(( by + 23 ))" text-anchor="middle" font-family="$SANS" font-size="18" font-weight="700" fill="$TEXT">$(esc "$n")</text>
  <text x="$cx" y="$(( by + 40 ))" text-anchor="middle" font-family="$MONO" font-size="11" font-weight="700" letter-spacing=".5" fill="$scol">$stext</text>
SVG
      names+=("$n ($alt_state)")
      k=$(( k + 1 ))
    done < "$tmp/roadmap.tsv"

    case "$best" in
      2) echo "  <circle cx=\"$cx\" cy=\"$LINE_Y\" r=\"11\" fill=\"$GREEN_NODE\"/>"
         echo "  <path d=\"M$(( cx - 5 )) $LINE_Y l3.5 3.5 l6.5 -7\" fill=\"none\" stroke=\"$TEXT\" stroke-width=\"2.5\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>" ;;
      1) echo "  <circle cx=\"$cx\" cy=\"$LINE_Y\" r=\"11\" fill=\"$ORANGE\" stroke=\"$BG\" stroke-width=\"3\"/>" ;;
      *) echo "  <circle cx=\"$cx\" cy=\"$LINE_Y\" r=\"9\" fill=\"$BG\" stroke=\"$GREY\" stroke-width=\"2.5\"/>" ;;
    esac
    # Conecta el nodo con la primera tarjeta.
    echo "  <line x1=\"$cx\" y1=\"$(( LINE_Y + 12 ))\" x2=\"$cx\" y2=\"112\" stroke=\"$BORDER\" stroke-width=\"1.5\"/>"

    joined="${names[0]}"; for (( j = 1; j < ${#names[@]}; j++ )); do joined+=" y ${names[$j]}"; done
    alt_parts+=("$year: $joined")
  done
  echo "</svg>"
} > "$tmp/roadmap.svg"

roadmap_alt="Hoja de ruta de certificaciones: ${alt_parts[0]}"
for (( j = 1; j < ${#alt_parts[@]}; j++ )); do roadmap_alt+=" → ${alt_parts[$j]}"; done
sed -i "s|__ALT__|$(esc "$roadmap_alt" | sed 's/[|&\\]/\\&/g')|" "$tmp/roadmap.svg"

# Frase bajo la línea de tiempo, según los estados.
join_y() { local out="" x; for x in "$@"; do out="${out:+$out y }la $x"; done; printf '%s' "$out"; }
mapfile -t got < <(awk -F'\t' '$3 == "obtenida" { print $1 }' "$tmp/roadmap.tsv")
mapfile -t doing < <(awk -F'\t' '$3 == "en_curso" { print $1 }' "$tmp/roadmap.tsv")
if (( ${#got[@]} == 0 )); then
  sentence="Ninguna obtenida todavía"
  if (( ${#doing[@]} == 1 )); then sentence+=": $(join_y "${doing[@]}") está en preparación y el resto son objetivos."
  elif (( ${#doing[@]} > 1 )); then sentence+=": $(join_y "${doing[@]}") están en preparación y el resto son objetivos."
  else sentence+=": todas son objetivos."; fi
else
  sentence="Obtenida: ${got[*]}."
  (( ${#got[@]} > 1 )) && sentence="Obtenidas: ${got[*]}."
  (( ${#doing[@]} > 0 )) && sentence+=" En preparación: ${doing[*]}."
  sentence+=" El resto son objetivos."
fi

cat > "$tmp/block.roadmap" <<HTML
<p align="center">
  <img src="assets/roadmap.svg" width="840" alt="$(esc "$roadmap_alt")">
</p>
<p align="center">$(esc "$sentence")</p>
HTML

# ───────────────────────── escribir resultados ─────────────────────────

mkdir -p "$ASSETS/now" "$ASSETS/writeups"
rm -f "$ASSETS"/writeups/*.svg          # las que salen del top se borran
cp "$tmp"/writeups/*.svg "$ASSETS/writeups/" 2>/dev/null || true
cp "$tmp"/now/*.svg "$ASSETS/now/"
cp "$tmp/roadmap.svg" "$ASSETS/roadmap.svg"

replace_block NOW "$tmp/block.now"
replace_block WRITEUPS "$tmp/block.writeups"
replace_block ROADMAP "$tmp/block.roadmap"

echo "Perfil actualizado: $total writeups ($i en portada), ${#years[@]} columnas en la hoja de ruta."
