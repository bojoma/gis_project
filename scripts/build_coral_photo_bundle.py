#!/usr/bin/env python3
"""Build a local bundle of target-annotated coral photos and GIS metadata."""

import argparse
import csv
import json
import re
import shutil
import tempfile
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path, PurePosixPath
from urllib.parse import quote


PROJECT_ROOT = Path(__file__).resolve().parents[1]
WORKSPACE_ROOT = PROJECT_ROOT.parent
DEFAULT_TAGLAB_ROOT = WORKSPACE_ROOT / "taglab_projects"
DEFAULT_COORDINATES_ROOT = WORKSPACE_ROOT / "data" / "cleaned_coordinates"
DEFAULT_PHOTO_ROOT = WORKSPACE_ROOT.parent / "camera_offloads"
DEFAULT_OUTPUT_DIR = PROJECT_ROOT / "coral_photo_bundle"
DEFAULT_GPS_OVERRIDES = PROJECT_ROOT / "gps_coordinate_overrides.csv"

CLASS_GROUPS = {
    "DLAB": "DLAB",
    "CNAT": "CNAT",
    "OANN": "ORBI",
    "OFAV": "ORBI",
    "OFRA": "ORBI",
    "PSTR": "Pseudodiploria",
    "PCLI": "Pseudodiploria",
    "MCAV": "MCAV",
    "MMEA": "MMEA",
    "DCYL": "DCYL",
    "DSTO": "DSTO",
    "MLAM": "Mycetophyllia",
    "MYCE": "Mycetophyllia",
    "SCUB": "Scolymia",
    "SLAC": "Scolymia",
    "EFAS": "EFAS",
    "ACER": "Acropora",
    "APAL": "Acropora",
    "RACR": "Acroporidae recruit",
    "ORBI": "ORBI",
    "RMEA": "Meandrinidae recruit",
    "PHAM": "PHAM",
}
TARGET_CLASSES = frozenset(CLASS_GROUPS)
SUBSTRATE_CODES = frozenset({"R", "U", "M", "D", "MD", "S", "B", "DS"})
COORDINATE_SUFFIX = "_photo_coordinates"
OUTPUT_MARKER = ".coral-photo-bundle"

ANNOTATION_FIELDS = [
    "project_folder",
    "photo_filename",
    "photo_path",
    "class",
    "taxon_group",
    "annotation_type",
    "colony_id",
    "substrate",
    "notes",
    "area_cm2",
    "perimeter_cm",
    "length_cm",
    "width_cm",
    "lat",
    "lon",
    "coordinate_match",
    "coordinate_source",
]


def normalize_key(value):
    return re.sub(r"[^a-z0-9]", "", value.casefold())


def discover_project_jsons(taglab_root):
    project_jsons = []
    for path in sorted(taglab_root.rglob("*.json")):
        if path.name in {"coral_dictionary.json", "template_project.json"}:
            continue
        if "backup" in path.name.casefold():
            continue
        if any(part.casefold().startswith("backups") for part in path.parts):
            continue
        project_jsons.append(path)
    return project_jsons


def coordinate_file_for_project(project_name, coordinates_root):
    coordinate_files = sorted(coordinates_root.rglob(f"*{COORDINATE_SUFFIX}.csv"))
    exact_matches = [
        path
        for path in coordinate_files
        if path.stem[: -len(COORDINATE_SUFFIX)].casefold() == project_name.casefold()
    ]
    if len(exact_matches) == 1:
        return exact_matches[0]
    if len(exact_matches) > 1:
        raise ValueError(
            f"Multiple exact coordinate files match project {project_name!r}: "
            + ", ".join(str(path) for path in exact_matches)
        )

    normalized_matches = [
        path
        for path in coordinate_files
        if normalize_key(path.stem[: -len(COORDINATE_SUFFIX)])
        == normalize_key(project_name)
    ]
    if len(normalized_matches) > 1:
        raise ValueError(
            f"Multiple coordinate files match project {project_name!r}: "
            + ", ".join(str(path) for path in normalized_matches)
        )
    return normalized_matches[0] if normalized_matches else None


def read_coordinate_file(path):
    with path.open("r", newline="", encoding="utf-8-sig") as file:
        reader = csv.DictReader(file)
        columns = {
            name.strip().casefold(): name
            for name in (reader.fieldnames or [])
            if name is not None
        }
        missing_fields = {"filename", "lat", "lon"} - columns.keys()
        if missing_fields:
            raise ValueError(
                f"{path} is missing required columns: "
                + ", ".join(sorted(missing_fields))
            )

        coordinates = {}
        for line_number, row in enumerate(reader, start=2):
            filename = (row.get(columns["filename"]) or "").strip()
            latitude_text = (row.get(columns["lat"]) or "").strip()
            longitude_text = (row.get(columns["lon"]) or "").strip()
            if not filename or not latitude_text or not longitude_text:
                continue
            try:
                latitude = float(latitude_text)
                longitude = float(longitude_text)
            except ValueError as exc:
                raise ValueError(
                    f"Invalid GPS coordinates in {path} at row {line_number}"
                ) from exc
            if not -90 <= latitude <= 90 or not -180 <= longitude <= 180:
                raise ValueError(
                    f"GPS coordinates out of range in {path} at row {line_number}"
                )

            key = Path(filename).stem.casefold()
            value = (latitude, longitude)
            if key in coordinates and coordinates[key] != value:
                raise ValueError(
                    f"Conflicting GPS coordinates for {filename!r} in {path}"
                )
            coordinates[key] = (*value, path.name)
    return coordinates


def load_project_coordinates(project_name, coordinates_root):
    path = coordinate_file_for_project(project_name, coordinates_root)
    if path is None:
        return {}
    return read_coordinate_file(path)


def load_unique_photo_coordinates(coordinates_root):
    candidates = defaultdict(set)
    sources = defaultdict(set)
    for path in sorted(coordinates_root.rglob(f"*{COORDINATE_SUFFIX}.csv")):
        for filename, (latitude, longitude, _) in read_coordinate_file(path).items():
            candidates[filename].add((latitude, longitude))
            sources[filename].add(path.name)

    return {
        filename: (*next(iter(values)), ", ".join(sorted(sources[filename])))
        for filename, values in candidates.items()
        if len(values) == 1
    }


def load_gps_overrides(path):
    if path is None or not path.is_file():
        return {}

    required_fields = {
        "project_folder",
        "photo_filename",
        "lat",
        "lon",
        "coordinate_source",
    }
    overrides = {}
    with path.open("r", newline="", encoding="utf-8-sig") as file:
        reader = csv.DictReader(file)
        columns = {
            name.strip().casefold(): name
            for name in (reader.fieldnames or [])
            if name is not None
        }
        missing_fields = required_fields - columns.keys()
        if missing_fields:
            raise ValueError(
                f"{path} is missing required columns: "
                + ", ".join(sorted(missing_fields))
            )

        for line_number, row in enumerate(reader, start=2):
            project_folder = (row.get(columns["project_folder"]) or "").strip()
            filename = (row.get(columns["photo_filename"]) or "").strip()
            latitude_text = (row.get(columns["lat"]) or "").strip()
            longitude_text = (row.get(columns["lon"]) or "").strip()
            source = (row.get(columns["coordinate_source"]) or "").strip()
            if not all((project_folder, filename, latitude_text, longitude_text, source)):
                raise ValueError(f"Incomplete GPS override in {path} at row {line_number}")
            project_path = _safe_project_path(project_folder)
            try:
                latitude = float(latitude_text)
                longitude = float(longitude_text)
            except ValueError as exc:
                raise ValueError(
                    f"Invalid GPS override in {path} at row {line_number}"
                ) from exc
            if not -90 <= latitude <= 90 or not -180 <= longitude <= 180:
                raise ValueError(
                    f"GPS override out of range in {path} at row {line_number}"
                )
            key = (project_path.as_posix().casefold(), Path(filename).stem.casefold())
            if key in overrides:
                raise ValueError(
                    f"Duplicate GPS override for {project_folder}/{filename} in {path}"
                )
            overrides[key] = (latitude, longitude, source)
    return overrides


def _measurement_values(annotation, annotation_type, px_to_mm):
    area = annotation.get("area", 0) if annotation_type == "region" else 0
    perimeter = annotation.get("perimeter", 0) if annotation_type == "region" else 0
    area_cm2 = float(area or 0) * (px_to_mm**2) / 100
    perimeter_cm = float(perimeter or 0) * px_to_mm / 10
    bbox = annotation.get("bbox", []) if annotation_type == "region" else []
    length_cm = width_cm = 0.0
    if isinstance(bbox, (list, tuple)) and len(bbox) == 4:
        width_px, height_px = bbox[2], bbox[3]
        length_cm = max(width_px, height_px) * px_to_mm / 10
        width_cm = min(width_px, height_px) * px_to_mm / 10
    return (
        round(area_cm2, 3),
        round(perimeter_cm, 3),
        round(length_cm, 3),
        round(width_cm, 3),
    )


def selected_annotations(image):
    annotations = image.get("annotations") or {}
    px_to_mm = float(image.get("map_px_to_mm_factor") or 1.0)
    selected = []
    annotation_sets = (
        ("region", annotations.get("regions", [])),
        ("point", annotations.get("points", [])),
    )
    for annotation_type, items in annotation_sets:
        for annotation in items:
            if not isinstance(annotation, dict):
                continue
            class_field = "class name" if annotation_type == "region" else "Class"
            class_name = str(annotation.get(class_field) or "").strip().upper()
            if class_name not in TARGET_CLASSES:
                continue
            area, perimeter, length, width = _measurement_values(
                annotation, annotation_type, px_to_mm
            )
            raw_note = str(
                annotation.get(
                    "note" if annotation_type == "region" else "Note", ""
                )
                or ""
            ).strip()
            substrate = raw_note.upper()
            selected.append(
                {
                    "class": class_name,
                    "taxon_group": CLASS_GROUPS[class_name],
                    "annotation_type": annotation_type,
                    "colony_id": annotation.get(
                        "id" if annotation_type == "region" else "Id", ""
                    ),
                    "substrate": substrate if substrate in SUBSTRATE_CODES else "",
                    "notes": raw_note if substrate not in SUBSTRATE_CODES else "",
                    "area_cm2": area,
                    "perimeter_cm": perimeter,
                    "length_cm": length,
                    "width_cm": width,
                }
            )
    return selected


def source_image_for(image, photo_root):
    channels = image.get("channels") or []
    rgb_channels = [
        channel
        for channel in channels
        if isinstance(channel, dict)
        and str(channel.get("type", "")).casefold() == "rgb"
    ]
    channel = rgb_channels[0] if rgb_channels else next(
        (item for item in channels if isinstance(item, dict)), None
    )
    if channel is None or not channel.get("filename"):
        raise ValueError(f"Image has no source channel: {image.get('name', '<unnamed>')}")

    source = Path(channel["filename"]).expanduser()
    if source.is_file():
        return source.resolve()

    if photo_root is not None:
        source_parts = source.parts
        camera_offloads_indexes = [
            index
            for index, part in enumerate(source_parts)
            if part.casefold() == "camera_offloads"
        ]
        if camera_offloads_indexes:
            relative_parts = source_parts[camera_offloads_indexes[-1] + 1 :]
            candidate = photo_root.joinpath(*relative_parts)
        elif not source.is_absolute():
            candidate = photo_root / source
        else:
            candidate = photo_root / source.name
        if candidate.is_file():
            return candidate.resolve()

    raise FileNotFoundError(f"Source photo not found: {source}")


def _safe_project_path(project_folder):
    path = PurePosixPath(project_folder)
    if path.is_absolute() or ".." in path.parts or not path.parts:
        raise ValueError(f"Unsafe TagLab project path: {project_folder!r}")
    return path


def photo_source_url(photo_path, photo_base_url):
    path = photo_path.as_posix()
    if not photo_base_url:
        return path
    return photo_base_url.rstrip("/") + "/" + quote(path, safe="/")


def collect_photos(
    taglab_root,
    coordinates_root,
    photo_root,
    photo_base_url,
    gps_overrides_path=None,
):
    if not taglab_root.is_dir():
        raise FileNotFoundError(f"TagLab project root not found: {taglab_root}")
    if not coordinates_root.is_dir():
        raise FileNotFoundError(f"Coordinate root not found: {coordinates_root}")

    project_jsons = discover_project_jsons(taglab_root)
    if not project_jsons:
        raise FileNotFoundError(f"No TagLab project JSON files found in {taglab_root}")

    unique_coordinates = load_unique_photo_coordinates(coordinates_root)
    gps_overrides = load_gps_overrides(gps_overrides_path)
    records = []
    for project_json in project_jsons:
        project_folder = project_json.parent.relative_to(taglab_root).as_posix()
        project_path = _safe_project_path(project_folder)
        coordinates = load_project_coordinates(
            project_json.parent.name, coordinates_root
        )
        with project_json.open("r", encoding="utf-8") as file:
            project = json.load(file)

        for image in project.get("images", []):
            if not isinstance(image, dict):
                continue
            annotations = selected_annotations(image)
            if not annotations:
                continue
            source = source_image_for(image, photo_root)
            filename = source.name
            photo_stem = Path(str(image.get("name") or filename)).stem.casefold()
            override_key = (project_path.as_posix().casefold(), photo_stem)
            coordinate = gps_overrides.get(override_key)
            coordinate_match = "track_timestamp" if coordinate else "project"
            if coordinate is None:
                coordinate = coordinates.get(photo_stem) or coordinates.get(
                    source.stem.casefold()
                )
            if coordinate is None:
                coordinate = unique_coordinates.get(photo_stem) or unique_coordinates.get(
                    source.stem.casefold()
                )
                coordinate_match = "unique_filename" if coordinate else "missing"
            relative_photo_path = PurePosixPath("photos") / project_path / filename
            records.append(
                {
                    "project_folder": project_folder,
                    "photo_filename": filename,
                    "photo_path": relative_photo_path.as_posix(),
                    "source": source,
                    "classes": sorted({row["class"] for row in annotations}),
                    "taxa": sorted({row["taxon_group"] for row in annotations}),
                    "substrates": sorted(
                        {
                            row["substrate"]
                            for row in annotations
                            if row["substrate"]
                        }
                    ),
                    "annotations": annotations,
                    "lat": coordinate[0] if coordinate else None,
                    "lon": coordinate[1] if coordinate else None,
                    "coordinate_match": coordinate_match,
                    "coordinate_source": coordinate[2] if coordinate else "",
                    "src": photo_source_url(relative_photo_path, photo_base_url),
                }
            )

    records.sort(key=lambda row: (row["project_folder"].casefold(), row["photo_filename"].casefold()))
    destinations = {}
    for record in records:
        relative = record["photo_path"]
        previous = destinations.get(relative)
        if previous is not None and previous != record["source"]:
            raise ValueError(f"Multiple source photos map to output path {relative}")
        destinations[relative] = record["source"]
    return records


def _write_json(path, value):
    with path.open("w", encoding="utf-8") as file:
        json.dump(value, file, ensure_ascii=False, indent=2)
        file.write("\n")


def write_bundle(output_dir, records):
    photos_dir = output_dir / "photos"
    photos_dir.mkdir(parents=True)

    annotations_rows = []
    class_counts = Counter()
    features = []
    photo_records = []
    copied_bytes = 0

    for record in records:
        destination = output_dir / record["photo_path"]
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(record["source"], destination)
        copied_bytes += destination.stat().st_size

        photo = {
            "src": record["src"],
            "photo_path": record["photo_path"],
            "filename": record["photo_filename"],
            "project": record["project_folder"],
            "classes": record["classes"],
            "taxa": record["taxa"],
            "substrates": record["substrates"],
            "annotation_count": len(record["annotations"]),
            "lat": record["lat"],
            "lon": record["lon"],
            "coordinate_match": record["coordinate_match"],
            "coordinate_source": record["coordinate_source"],
        }
        photo_records.append(photo)

        for annotation in record["annotations"]:
            class_counts[annotation["class"]] += 1
            annotations_rows.append(
                {
                    "project_folder": record["project_folder"],
                    "photo_filename": record["photo_filename"],
                    "photo_path": record["photo_path"],
                    **annotation,
                    "lat": record["lat"] if record["lat"] is not None else "",
                    "lon": record["lon"] if record["lon"] is not None else "",
                    "coordinate_match": record["coordinate_match"],
                    "coordinate_source": record["coordinate_source"],
                }
            )

        if record["lat"] is not None and record["lon"] is not None:
            features.append(
                {
                    "type": "Feature",
                    "properties": {
                        key: photo[key]
                        for key in (
                            "src",
                            "photo_path",
                            "filename",
                            "project",
                            "classes",
                            "taxa",
                            "substrates",
                            "annotation_count",
                            "coordinate_match",
                            "coordinate_source",
                        )
                    },
                    "geometry": {
                        "type": "Point",
                        "coordinates": [record["lon"], record["lat"]],
                    },
                }
            )

    with (output_dir / "photo_annotations.csv").open(
        "w", newline="", encoding="utf-8"
    ) as file:
        writer = csv.DictWriter(file, fieldnames=ANNOTATION_FIELDS)
        writer.writeheader()
        writer.writerows(annotations_rows)

    _write_json(output_dir / "photos.json", photo_records)
    _write_json(
        output_dir / "photo_points.geojson",
        {"type": "FeatureCollection", "features": features},
    )

    missing_gps = [
        {
            "project_folder": record["project_folder"],
            "photo_filename": record["photo_filename"],
            "photo_path": record["photo_path"],
            "classes": record["classes"],
        }
        for record in records
        if record["lat"] is None or record["lon"] is None
    ]
    report = {
        "built_at_utc": datetime.now(timezone.utc).isoformat(),
        "photo_count": len(records),
        "annotation_count": len(annotations_rows),
        "geotagged_photo_count": len(features),
        "missing_gps_photo_count": len(missing_gps),
        "copied_photo_bytes": copied_bytes,
        "coordinate_match_counts": dict(
            sorted(Counter(record["coordinate_match"] for record in records).items())
        ),
        "class_annotation_counts": {
            class_name: class_counts[class_name] for class_name in sorted(TARGET_CLASSES)
        },
        "missing_gps_photos": missing_gps,
    }
    _write_json(output_dir / "build_report.json", report)
    (output_dir / OUTPUT_MARKER).write_text(
        "Generated by scripts/build_coral_photo_bundle.py\n", encoding="utf-8"
    )
    return report


def build_bundle(output_dir, records, replace_existing=False):
    output_dir = output_dir.expanduser().resolve()
    if output_dir.exists() and not replace_existing:
        raise FileExistsError(
            f"Output directory already exists: {output_dir}. "
            "Choose a new --output-dir or pass --replace."
        )
    if output_dir.exists() and not (output_dir / OUTPUT_MARKER).is_file():
        raise ValueError(
            f"Refusing to replace unmarked directory: {output_dir}"
        )
    if not records:
        raise ValueError("No photos matched the selected TagLab annotation classes")

    output_dir.parent.mkdir(parents=True, exist_ok=True)
    staging_dir = Path(
        tempfile.mkdtemp(prefix=f".{output_dir.name}-building-", dir=output_dir.parent)
    )
    backup_dir = None
    try:
        report = write_bundle(staging_dir, records)
        if output_dir.exists():
            backup_dir = output_dir.with_name(f".{output_dir.name}-previous")
            if backup_dir.exists():
                raise FileExistsError(
                    f"Replacement backup path already exists: {backup_dir}"
                )
            output_dir.replace(backup_dir)
        try:
            staging_dir.replace(output_dir)
        except Exception:
            if backup_dir is not None:
                backup_dir.replace(output_dir)
                backup_dir = None
            raise
        if backup_dir is not None:
            shutil.rmtree(backup_dir)
            backup_dir = None
        return report
    finally:
        if staging_dir.exists():
            shutil.rmtree(staging_dir)


def parse_args():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--taglab-root", type=Path, default=DEFAULT_TAGLAB_ROOT)
    parser.add_argument(
        "--coordinates-root", type=Path, default=DEFAULT_COORDINATES_ROOT
    )
    parser.add_argument("--photo-root", type=Path, default=DEFAULT_PHOTO_ROOT)
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR)
    parser.add_argument(
        "--gps-overrides",
        type=Path,
        default=DEFAULT_GPS_OVERRIDES,
        help="Auditable coordinates recovered from timestamp-matched GPS tracks",
    )
    parser.add_argument(
        "--photo-base-url",
        help=(
            "Optional public URL prefix for photo objects, e.g. "
            "https://storage.googleapis.com/BUCKET. Defaults to local relative paths."
        ),
    )
    parser.add_argument(
        "--replace",
        action="store_true",
        help="Replace an existing output directory created by this script",
    )
    return parser.parse_args()


def main():
    args = parse_args()
    records = collect_photos(
        args.taglab_root.expanduser().resolve(),
        args.coordinates_root.expanduser().resolve(),
        args.photo_root.expanduser().resolve() if args.photo_root else None,
        args.photo_base_url,
        args.gps_overrides.expanduser().resolve() if args.gps_overrides else None,
    )
    report = build_bundle(args.output_dir, records, replace_existing=args.replace)
    print(
        f"Built {report['photo_count']} photos "
        f"({report['geotagged_photo_count']} with GPS, "
        f"{report['missing_gps_photo_count']} missing GPS) in "
        f"{args.output_dir.expanduser().resolve()}"
    )
    print(f"Copied {report['copied_photo_bytes']:,} photo bytes")


if __name__ == "__main__":
    main()
