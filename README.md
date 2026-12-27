## About

Bash script that imports ebooks into a [Calibre](https://calibre-ebook.com) library and gets them ready for a Kindle.

For each book not processed yet it:

1. fetches metadata and a cover, and applies them only when the fetched title matches the book
2. polishes the EPUB (smart punctuation, unused CSS removed, images compressed, upgraded to EPUB 3), converting one from another format first if the book has no EPUB
3. polishes the AZW3, or converts one from the polished EPUB using a Kindle output profile
4. writes the final metadata into every other format (MOBI, PDF, ...)

Source files are never modified or deleted. All changes happen on the copies inside the calibre library.
Note: as per the Calibre docs, polishing only works for AZW3 or EPUB formats.

## Configuration Options

/etc/defaults/calibre or environment variables

`DOWNLOADS`
Where new ebooks arrive, one book per directory (for example a Readarr/Chaptarr library). Default `/books`.
`LIBRARY`
Calibre library: the content server URL (`http://localhost:8081/#library_id`) when calibre is running, otherwise a path.
`CALIBRE_PATH`
Path to calibre installation.
`STATE_DIR`
Remembers imported directories and processed book ids so books are only polished once.
`IMPORT_FORMATS`
File extensions to import.
`CONVERT_FORMATS`
Formats used, in order, to build an EPUB when a book has none.
`OUTPUT_FORMAT`
Kindle ebook format extension. Default `azw3`.
`PROFILE`
Device profile. Default `kindle_pw3` (Kindle Paperwhite 3 and later).
`POLISH_OPTS`
Extra `ebook-polish` options.
`METADATA_SOURCES`
Comma separated metadata sources. Default `Google`; Amazon.com tends to time out.

When the calibre GUI or content server is running, writes must go through the content server.
Enable "Allow un-authenticated local connections to make changes" (`local_write True` in `server-config.txt`).

## Example usage

Run it inside the [linuxserver calibre](https://docs.linuxserver.io/images/docker-calibre/) container from a cron on the host:

```
*/30 * * * * docker exec -i -u 568:568 -e HOME=/config ix-calibre-calibre-1 bash -s < /root/calibre-kindle-processing/updatecalibre.sh >> /var/log/updatecalibre.log 2>&1
```

Runs never overlap. To redo a book, remove its id from `$STATE_DIR/polished.books`.

Calibre-Web pointed at the same library works well for reading in a browser, OPDS and sending books to a Kindle.
