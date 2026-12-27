#!/usr/bin/env bash
# Imports new ebooks into a calibre library, then for each book not yet processed:
# fetches metadata + cover, polishes the EPUB (made from another format if missing),
# polishes or creates the Kindle AZW3, and embeds the metadata into every format.
# Source files are never modified or deleted; all work happens on the calibre library's copies.

[[ -f /etc/defaults/calibre ]] && . /etc/defaults/calibre

: "${DOWNLOADS:=/books}"                # where new ebooks arrive, one book per directory
: "${LIBRARY:=http://localhost:8081/#calibre-library}"  # content server URL, or a path if calibre is not running
: "${CALIBRE_PATH:=/usr/bin}"
: "${STATE_DIR:=/config/updatecalibre}" # remembers imported directories and processed book ids
: "${IMPORT_FORMATS:=epub azw3 azw mobi prc fb2 lit odt docx rtf pdf cbz cbr}"
: "${CONVERT_FORMATS:=azw3 azw mobi prc fb2 lit odt docx rtf}"  # usable sources for making an EPUB
: "${OUTPUT_FORMAT:=azw3}"
: "${PROFILE:=kindle_pw3}"              # 'kindle_pw3' = Paperwhite 3 and later, see ebook-convert --output-profile
: "${POLISH_OPTS:=--smarten-punctuation --remove-unused-css --compress-images}"
: "${METADATA_SOURCES:=Google}"        # comma separated; Amazon.com is left out, it times out (~2 min/book) with no results

mkdir -p "$STATE_DIR"
IMPORTED="$STATE_DIR/imported.dirs"
PROCESSED="$STATE_DIR/polished.books"
touch "$IMPORTED" "$PROCESSED"

# one run at a time; cron may fire again while a long run is still going
exec 9>"$STATE_DIR/lock"
flock -n 9 || { echo "another run is in progress, exiting"; exit 0; }

log() { echo "$(date '+%F %T') $*"; }
cdb() { "$CALIBRE_PATH"/calibredb --with-library="$LIBRARY" "$@"; }
polish() {  # $1 in, $2 out, rest: extra opts; output goes to $work/polish.log
  # shellcheck disable=SC2086
  "$CALIBRE_PATH"/ebook-polish $POLISH_OPTS "${@:3}" "$1" "$2" >"$work/polish.log" 2>&1 && return
  # calibre's CSS cleanup crashes on some books (KeyError on a page name); the other steps still work
  [[ $POLISH_OPTS == *--remove-unused-css* ]] || return 1
  log "  polish failed, retrying without --remove-unused-css"
  # shellcheck disable=SC2086
  "$CALIBRE_PATH"/ebook-polish ${POLISH_OPTS//--remove-unused-css/} "${@:3}" "$1" "$2" >"$work/polish.log" 2>&1
}

# --- import: one calibre book per new source directory ---
name_filter=()
for ext in $IMPORT_FORMATS; do name_filter+=(-o -iname "*.$ext"); done

while read -r dir; do
  [[ -z $dir ]] && continue
  grep -qxF "$dir" "$IMPORTED" && continue
  log "importing $dir"
  if out=$(cdb add --one-book-per-directory "$dir" 2>&1); then
    echo "$out" | grep -E "Added book ids|already exist" || true
    echo "$dir" >> "$IMPORTED"
  else
    log "import failed for $dir: $out"
  fi
done <<<"$(find "$DOWNLOADS" -type f \( "${name_filter[@]:1}" \) -printf '%h\n' | sort -u)"

# --- process: metadata, polish, kindle format ---
normalize() { tr '[:upper:]' '[:lower:]' <<<"$1" | tr -cd '[:alnum:]'; }
IFS=, read -ra sources <<<"$METADATA_SOURCES"
source_opts=()
for s in "${sources[@]}"; do source_opts+=(--allowed-plugin="$s"); done

# runs in a subshell so the temp dir trap and variables stay per book
process_book() (
  id=$1
  work=$(mktemp -d) || exit 1
  trap 'rm -rf "$work"' EXIT

  meta=$(cdb list --search="id:$id" --fields=title,authors,identifiers --for-machine) || return 1
  title=$(jq -r '.[0].title' <<<"$meta")
  authors=$(jq -r '.[0].authors' <<<"$meta")
  isbn=$(jq -r '.[0].identifiers.isbn // empty' <<<"$meta")
  log "processing $id: $title by $authors${isbn:+ (isbn $isbn)}"

  # metadata: only accept a result whose title matches; an ISBN lookup can still return a different book
  if "$CALIBRE_PATH"/fetch-ebook-metadata --title="$title" --authors="$authors" ${isbn:+--isbn="$isbn"} "${source_opts[@]}" \
      --cover="$work/cover.jpg" --opf >"$work/fetched.opf" 2>"$work/fetch.log"; then
    fetched_title=$(sed -n 's:.*<dc\:title>\(.*\)</dc\:title>.*:\1:p' "$work/fetched.opf" | head -1)
    a=$(normalize "$title") b=$(normalize "$fetched_title")
    if [[ -n $b && ( $a == *"$b"* || $b == *"$a"* ) ]]; then
      cdb set_metadata "$id" "$work/fetched.opf" >/dev/null || return 1
      [[ -s $work/cover.jpg ]] && { cdb set_metadata "$id" --field "cover:$work/cover.jpg" >/dev/null || return 1; }
      log "  metadata updated (matched \"$fetched_title\")"
    else
      log "  metadata skipped: fetched \"$fetched_title\" does not match \"$title\""
    fi
  else
    log "  no metadata found, keeping existing"
  fi

  # export the library's copies with the current metadata and cover
  cdb export --single-dir --to-dir="$work/book" --template=book --dont-update-metadata "$id" >/dev/null || return 1
  out="$work/book"
  [[ -s $out/book.jpg ]] && cover=(--cover="$out/book.jpg") || cover=()

  # EPUB: polish it, or build it from the best other format
  epub="$out/book.epub"
  if [[ ! -f $epub ]]; then
    src=""
    for fmt in $CONVERT_FORMATS; do [[ -f $out/book.$fmt ]] && { src="$out/book.$fmt"; break; }; done
    if [[ -n $src ]]; then
      log "  converting ${src##*.} to epub"
      "$CALIBRE_PATH"/ebook-convert "$src" "$epub" >"$work/convert.log" 2>&1 || { log "  epub conversion failed"; return 1; }
    fi
  fi
  if [[ -f $epub ]]; then
    log "  polishing epub"
    polish "$epub" "$work/polished.epub" --upgrade-book "${cover[@]}" --opf="$out/book.opf" || { log "  epub polish failed"; return 1; }
    cdb add_format "$id" "$work/polished.epub" || return 1
  fi

  # Kindle format: polish an existing one, otherwise build it from the polished EPUB
  if [[ -f $out/book.$OUTPUT_FORMAT ]]; then
    log "  polishing $OUTPUT_FORMAT"
    polish "$out/book.$OUTPUT_FORMAT" "$work/polished.$OUTPUT_FORMAT" "${cover[@]}" --opf="$out/book.opf" \
      || { log "  $OUTPUT_FORMAT polish failed"; return 1; }
  elif [[ -f $work/polished.epub ]]; then
    log "  converting epub to $OUTPUT_FORMAT ($PROFILE)"
    "$CALIBRE_PATH"/ebook-convert "$work/polished.epub" "$work/polished.$OUTPUT_FORMAT" --output-profile="$PROFILE" \
      >"$work/convert.log" 2>&1 || { log "  $OUTPUT_FORMAT conversion failed"; return 1; }
  else
    log "  no epub or $OUTPUT_FORMAT source, nothing to polish"
  fi
  [[ -f $work/polished.$OUTPUT_FORMAT ]] && { cdb add_format "$id" "$work/polished.$OUTPUT_FORMAT" || return 1; }

  # write the final metadata into the remaining formats (mobi, pdf, ...)
  cdb embed_metadata "$id" >/dev/null || return 1
)

for id in $(cdb list --fields=id --for-machine | jq -r '.[].id'); do
  grep -qxF "$id" "$PROCESSED" && continue
  if process_book "$id"; then
    echo "$id" >> "$PROCESSED"
  else
    log "  failed, will retry next run"
  fi
done
log "done"
