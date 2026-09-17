#!/usr/bin/env python3
"""
Download JRA55-do v1.6.0 data from ESGF/input4MIPs.

Examples
--------
Download wind, temperature, humidity, pressure for 1980-2020:

    python download_jra55do.py \
        --variables uas,vas,tas,huss,psl \
        --start-year 1980 \
        --end-year 2020 \
        --output ./JRA55-do

Download precipitation and radiation for 2000:

    python download_jra55do.py \
        --variables prra,prsn,rsds,rlds \
        --start-year 2000 \
        --end-year 2000

List matching files without downloading:

    python download_jra55do.py \
        --variables uas,vas \
        --start-year 2010 \
        --end-year 2012 \
        --dry-run
"""

import argparse
import json
import re
import sys
import time
from pathlib import Path
from urllib.parse import urlencode, urlparse
from urllib.request import Request, urlopen
from urllib.error import HTTPError, URLError


SEARCH_URL = "https://esgf-node.llnl.gov/esg-search/search/"

# JRA55-do v1.6.0 identifiers
BASE_QUERY = {
    "project": "input4MIPs",
    "mip_era": "CMIP6Plus",
    "target_mip": "OMIP",
    "institution_id": "MRI",
    "source_id": "MRI-JRA55-do-1-6-0",
    "type": "File",
    "latest": "true",
    "format": "application/solr+json",
}


def esgf_search(variable, limit=500):
    """Return ESGF file records for one variable."""
    records = []
    offset = 0

    while True:
        params = BASE_QUERY.copy()
        params.update({
            "variable_id": variable,
            "limit": limit,
            "offset": offset,
        })

        url = SEARCH_URL + "?" + urlencode(params)
        print(f"Searching ESGF for {variable} ...", file=sys.stderr)

        req = Request(
            url,
            headers={"User-Agent": "jra55do-downloader/1.0"}
        )

        try:
            with urlopen(req, timeout=60) as response:
                payload = json.load(response)
        except (HTTPError, URLError) as exc:
            raise RuntimeError(
                f"ESGF search failed for {variable}: {exc}\n"
                f"Search URL:\n{url}"
            ) from exc

        response = payload["response"]
        docs = response.get("docs", [])
        records.extend(docs)

        offset += len(docs)

        if not docs or offset >= response.get("numFound", 0):
            break

    return records


def http_url(record):
    """Extract the normal HTTP download URL from an ESGF record."""
    urls = record.get("url", [])

    if isinstance(urls, str):
        urls = [urls]

    # Prefer HTTPS HTTPServer entries.
    candidates = []

    for entry in urls:
        # ESGF usually stores:
        # URL|mime-type|service-name
        parts = entry.split("|")
        url = parts[0]
        service = parts[-1] if len(parts) > 1 else ""

        if service == "HTTPServer":
            candidates.append(url)

    if not candidates:
        # Fallback: any non-OPeNDAP HTTP/HTTPS link.
        for entry in urls:
            url = entry.split("|")[0]
            if url.startswith(("http://", "https://")):
                candidates.append(url)

    if not candidates:
        return None

    candidates.sort(
        key=lambda x: (
            not x.startswith("https://"),
            len(x)
        )
    )

    return candidates[0]


def year_from_filename(filename):
    """
    Extract starting year from names such as

    uas_..._197101010000-197112312100.nc
    friver_..._19710101-19711231.nc
    """
    match = re.search(r"_(\d{4})\d{4,8}-\d{4}", filename)

    if match:
        return int(match.group(1))

    return None


def select_files(records, start_year, end_year):
    selected = {}

    for record in records:
        url = http_url(record)

        if not url:
            continue

        filename = Path(urlparse(url).path).name

        if not filename.endswith(".nc"):
            continue

        year = year_from_filename(filename)

        # Exclude fixed/climatological files when a year range
        # has explicitly been requested.
        if year is None:
            continue

        if start_year <= year <= end_year:
            # Using filename as key removes replicated ESGF copies.
            selected.setdefault(filename, url)

    return sorted(selected.items())


def download(url, destination, retries=5):
    """
    Download one file.

    Uses a .part file and attempts HTTP Range requests so interrupted
    downloads can normally be resumed.
    """
    partial = destination.with_suffix(destination.suffix + ".part")

    if destination.exists():
        print(f"Already exists: {destination}")
        return

    for attempt in range(1, retries + 1):
        existing = partial.stat().st_size if partial.exists() else 0

        headers = {
            "User-Agent": "jra55do-downloader/1.0",
        }

        if existing:
            headers["Range"] = f"bytes={existing}-"
            print(
                f"Resuming {destination.name} "
                f"from {existing / 1024**2:.1f} MiB"
            )
        else:
            print(f"Downloading {destination.name}")

        req = Request(url, headers=headers)

        try:
            with urlopen(req, timeout=120) as response:
                status = getattr(response, "status", 200)

                # If server ignored Range request, start from scratch.
                if existing and status != 206:
                    existing = 0
                    mode = "wb"
                else:
                    mode = "ab" if existing else "wb"

                total_header = response.headers.get("Content-Length")
                total = int(total_header) if total_header else None

                if total is not None:
                    total += existing

                downloaded = existing
                last_report = time.time()

                with partial.open(mode) as fh:
                    while True:
                        chunk = response.read(8 * 1024 * 1024)

                        if not chunk:
                            break

                        fh.write(chunk)
                        downloaded += len(chunk)

                        if time.time() - last_report > 5:
                            if total:
                                pct = 100 * downloaded / total
                                print(
                                    f"  {downloaded / 1024**2:,.1f} / "
                                    f"{total / 1024**2:,.1f} MiB "
                                    f"({pct:.1f}%)"
                                )
                            else:
                                print(
                                    f"  {downloaded / 1024**2:,.1f} MiB"
                                )

                            last_report = time.time()

            partial.rename(destination)
            print(f"Finished: {destination}")
            return

        except (HTTPError, URLError, TimeoutError) as exc:
            print(
                f"Download attempt {attempt}/{retries} failed: {exc}",
                file=sys.stderr
            )

            if attempt == retries:
                raise

            time.sleep(min(5 * attempt, 30))


def main():
    parser = argparse.ArgumentParser(
        description="Download JRA55-do v1.6.0 from ESGF/input4MIPs"
    )

    parser.add_argument(
        "--variables",
        required=True,
        help="Comma-separated variables, e.g. uas,vas,tas,huss,psl"
    )

    parser.add_argument(
        "--start-year",
        type=int,
        required=True
    )

    parser.add_argument(
        "--end-year",
        type=int,
        required=True
    )

    parser.add_argument(
        "--output",
        default="./JRA55-do",
        help="Output directory (default: ./JRA55-do)"
    )

    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print matching files without downloading them"
    )

    args = parser.parse_args()

    if args.start_year < 1958:
        parser.error("JRA55-do starts in 1958.")

    if args.end_year > 2024:
        parser.error("JRA55-do v1.6.0 ends in 2024.")

    if args.end_year < args.start_year:
        parser.error("--end-year must be >= --start-year")

    variables = [
        x.strip()
        for x in args.variables.split(",")
        if x.strip()
    ]

    output_root = Path(args.output)
    output_root.mkdir(parents=True, exist_ok=True)

    total_files = 0

    for variable in variables:
        records = esgf_search(variable)

        files = select_files(
            records,
            args.start_year,
            args.end_year
        )

        if not files:
            print(
                f"No files found for {variable} "
                f"({args.start_year}-{args.end_year})",
                file=sys.stderr
            )
            continue

        print(
            f"\n{variable}: found {len(files)} files "
            f"for {args.start_year}-{args.end_year}"
        )

        variable_dir = output_root / variable
        variable_dir.mkdir(parents=True, exist_ok=True)

        for filename, url in files:
            total_files += 1

            if args.dry_run:
                print(url)
                continue

            destination = variable_dir / filename
            download(url, destination)

    print(f"\nMatched {total_files} files.")


if __name__ == "__main__":
    main()
