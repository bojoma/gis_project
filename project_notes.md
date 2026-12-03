# Hurricane Hole coral photo atlas

The Quarto atlas combines a filterable photo gallery with a map of coral
observations. Photo files are served from the public Google Cloud Storage
bucket; the generated metadata and site files remain small enough for Git.
The photo gallery captions show taxa only and can be filtered by taxon and
substrate.

## Render and preview locally

Install Quarto, then run these commands from this repository's root:

```bash
quarto render
python3 -m http.server 8000 --directory _site
```

Then open <http://localhost:8000>. Serving the rendered site over HTTP is
required because the page fetches its JSON and GeoJSON data. The map libraries
and satellite tiles are loaded from external services, and the photos load
from the public bucket. Quarto 1.6.43 was used to test this project on macOS
12; newer releases may require a newer macOS.

## Publish the site

The GitHub Actions workflow in `.github/workflows/publish.yml` renders and
deploys the site to GitHub Pages whenever changes are pushed to `main`.
Configure the repository's **Settings → Pages → Build and deployment** source
as **GitHub Actions**. The public site URL is
<https://bojoma.github.io/gis_project/>.

The site publishes photo metadata and precise survey coordinates. The original
photos are loaded from the public Google Cloud Storage bucket.

## Prepare the coral photo and map bundle

The bundle builder reads active TagLab project JSON files, the cleaned GPS
coordinate tables, and the original camera-offload photos. It includes photos
with at least one of these annotation classes:

- `DLAB`, `CNAT`, `OANN`, `OFAV`, `OFRA`, `PSTR`, `PCLI`, `MCAV`, `MMEA`,
  `DCYL`, `DSTO`, `EFAS`, `ORBI`, `RMEA`, and `PHAM`.
- All TagLab dictionary classes for Mycetophyllia (`MLAM`, `MYCE`), Scolymia
  (`SCUB`, `SLAC`), and Acropora (`ACER`, `APAL`), plus `RACR`
  (Recruit_Acroporidae).

The substrate filter uses the currently recorded codes: `R` (on root), `U`
(under mangrove prop roots), `M` (under living canopy), `D` (under dead
mangroves), `MD` (within 1 m of dead mangrove canopy), `S` (along rocky
shoreline), `B` (more than 1 m from shoreline), and `DS` (dead mangroves at
shoreline). Blank values are excluded from the filter until they are reviewed.
Unrecognized free-text values from TagLab's note field are retained in the
`notes` column of `photo_annotations.csv`, not treated as substrate codes.
Review and complete these classifications before treating the filter as
final. The builder regenerates this CSV from TagLab projects, so edits made
only to the generated CSV will be overwritten by a rebuild.

The bundle builder reads active TagLab project JSON files, cleaned GPS
coordinate tables, and original camera-offload photos. Those source datasets
are not included in this standalone site repository. To rebuild the bundle,
pass the paths to the source data on your computer, for example:

```bash
python3 scripts/build_coral_photo_bundle.py \
  --taglab-root /path/to/taglab_projects \
  --coordinates-root /path/to/cleaned_coordinates \
  --photo-root /path/to/camera_offloads \
  --photo-base-url https://storage.googleapis.com/stj_hh_2026_survey_photos \
  --replace
```

By default, the builder creates the local-only `coral_photo_bundle/`
directory. It preserves survey/project
subfolders under `photos/` so same-named images from different surveys remain
distinct. The output contains:

- `photos/` — image files to upload to a bucket.
- `photos.json` — one record per selected photo, including its classes and
  nullable GPS coordinates.
- `photo_annotations.csv` — one row per selected annotation, with measurements
  and coordinates where available.
- `photo_points.geojson` — points for photos with GPS coordinates.
- `build_report.json` — class counts, copied size, and a list of photos whose
  GPS is missing.

The current TagLab data yields about 2 GB of matching images. The builder keeps
photos without a GPS match and lists them in `build_report.json`; they are
included in `photos.json` but not mapped in the GeoJSON. Coordinate matching
uses the project name first, then permits a cross-project filename fallback
only when that filename has one unique coordinate pair across all cleaned
tables. The chosen matching mode and source table are recorded for auditing.
It does not infer a location.

`gps_coordinate_overrides.csv` contains manually audited matches recovered
from synchronized camera and GPS track timestamps. For the April 28 yellow
camera photos, the camera EXIF times match points in `oc_blue_4-28-26.csv`
within one second. The track is used as the location source; the coordinate
provenance and time offset are retained in the override table and bundle.
`P4281002.JPG` remains unlocated because its camera time is 25 seconds after
the end of the red track.

The generated photos directory is ignored by Git so large images are not added
to the repository. Rebuild an existing bundle with `--replace`; this option
only replaces a directory marked as generated by this script.

The script prepares files locally; it does not create a bucket, upload images,
or change bucket access. Upload only the `photos/` directory after reviewing
the generated metadata and your bucket's intended access policy. To generate
photo URLs in the metadata for a bucket, pass its URL prefix, for example:

```bash
gcloud storage rsync coral_photo_bundle/photos \
  gs://YOUR_BUCKET/photos --recursive

python3 scripts/build_coral_photo_bundle.py \
  --photo-base-url https://storage.googleapis.com/YOUR_BUCKET
```
