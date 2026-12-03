import csv
import json
import tempfile
import unittest
from pathlib import Path

if __package__ and __package__.startswith("gis_project."):
    from ..scripts.build_coral_photo_bundle import (
        build_bundle,
        collect_photos,
        coordinate_file_for_project,
        load_unique_photo_coordinates,
        selected_annotations,
    )
else:
    from scripts.build_coral_photo_bundle import (
        build_bundle,
        collect_photos,
        coordinate_file_for_project,
        load_unique_photo_coordinates,
        selected_annotations,
    )


class CoralPhotoBundleTests(unittest.TestCase):
    def test_selected_taxa_include_requested_genera_and_recruits(self):
        image = {
            "map_px_to_mm_factor": "1",
            "annotations": {
                "regions": [
                    {"class name": "myce", "id": 2, "area": 100, "note": "r"},
                    {"class name": "RACR", "id": 3},
                    {"class name": "SSID", "id": 4},
                ],
                "points": [{"Class": "scub", "Id": 5, "Note": "same genet"}],
            },
        }

        annotations = selected_annotations(image)

        self.assertEqual(
            {annotation["class"] for annotation in annotations},
            {"MYCE", "RACR", "SCUB"},
        )
        self.assertEqual(
            {annotation["taxon_group"] for annotation in annotations},
            {"Mycetophyllia", "Acroporidae recruit", "Scolymia"},
        )
        self.assertEqual(
            {annotation["substrate"] for annotation in annotations},
            {"R", ""},
        )
        self.assertEqual(
            {annotation["notes"] for annotation in annotations},
            {"", "same genet"},
        )
        mycetophyllia_annotation = next(
            row for row in annotations if row["class"] == "MYCE"
        )
        self.assertEqual(mycetophyllia_annotation["area_cm2"], 1.0)
        self.assertEqual(mycetophyllia_annotation["substrate"], "R")

    def test_coordinate_match_prefers_exact_project_file(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            (root / "nb_blue_2-5-26_photo_coordinates.csv").touch()
            (root / "nb_blue-2-5-26_photo_coordinates.csv").touch()

            match = coordinate_file_for_project("nb_blue_2-5-26", root)

            self.assertEqual(match.name, "nb_blue_2-5-26_photo_coordinates.csv")

    def test_global_coordinate_fallback_requires_one_unique_location(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            first = root / "survey_a_photo_coordinates.csv"
            second = root / "survey_b_photo_coordinates.csv"
            with first.open("w", newline="", encoding="utf-8") as file:
                writer = csv.DictWriter(file, fieldnames=["filename", "lat", "lon"])
                writer.writeheader()
                writer.writerows(
                    [
                        {"filename": "P1", "lat": "18.3", "lon": "-64.6"},
                        {"filename": "P2", "lat": "18.3", "lon": "-64.6"},
                    ]
                )
            with second.open("w", newline="", encoding="utf-8") as file:
                writer = csv.DictWriter(file, fieldnames=["filename", "lat", "lon"])
                writer.writeheader()
                writer.writerow({"filename": "P2", "lat": "18.4", "lon": "-64.7"})

            coordinates = load_unique_photo_coordinates(root)

            self.assertEqual(
                coordinates["p1"],
                (18.3, -64.6, "survey_a_photo_coordinates.csv"),
            )
            self.assertNotIn("p2", coordinates)

    def test_builds_photos_and_gis_outputs_and_keeps_missing_gps(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            root = Path(temp_dir)
            taglab_root = root / "taglab_projects"
            project_dir = taglab_root / "owner" / "survey_1"
            coordinate_root = root / "coordinates"
            photo_root = root / "camera_offloads"
            output_dir = root / "bundle"
            project_dir.mkdir(parents=True)
            coordinate_root.mkdir()
            source_a = photo_root / "owner" / "survey_1" / "P1.JPG"
            source_b = photo_root / "owner" / "survey_1" / "P2.JPG"
            source_c = photo_root / "owner" / "survey_1" / "P3.JPG"
            source_a.parent.mkdir(parents=True)
            source_a.write_bytes(b"photo one")
            source_b.write_bytes(b"photo two")
            source_c.write_bytes(b"photo three")
            project = {
                "images": [
                    {
                        "name": "P1",
                        "channels": [{"filename": str(source_a), "type": "RGB"}],
                        "annotations": {
                            "regions": [
                                {"class name": "DLAB", "id": 7, "area": 100, "note": "R"},
                                {"class name": "SSID", "id": 8},
                            ],
                            "points": [{"Class": "ORBI", "Id": 9, "Note": "same genet"}],
                        },
                    },
                    {
                        "name": "P2",
                        "channels": [{"filename": str(source_b), "type": "RGB"}],
                        "annotations": {
                            "regions": [{"class name": "PHAM", "id": 10}],
                            "points": [],
                        },
                    },
                    {
                        "name": "P3",
                        "channels": [{"filename": str(source_c), "type": "RGB"}],
                        "annotations": {
                            "regions": [{"class name": "PHAM", "id": 11}],
                            "points": [],
                        },
                    },
                ]
            }
            (project_dir / "survey_1.json").write_text(
                json.dumps(project), encoding="utf-8"
            )
            with (coordinate_root / "survey_1_photo_coordinates.csv").open(
                "w", newline="", encoding="utf-8"
            ) as file:
                writer = csv.DictWriter(file, fieldnames=["filename", "lat", "lon"])
                writer.writeheader()
                writer.writerow({"filename": "P1", "lat": "18.3", "lon": "-64.6"})
            override_path = root / "gps_coordinate_overrides.csv"
            with override_path.open("w", newline="", encoding="utf-8") as file:
                writer = csv.DictWriter(
                    file,
                    fieldnames=[
                        "project_folder",
                        "photo_filename",
                        "lat",
                        "lon",
                        "coordinate_source",
                    ],
                )
                writer.writeheader()
                writer.writerow(
                    {
                        "project_folder": "owner/survey_1",
                        "photo_filename": "P2.JPG",
                        "lat": "18.4",
                        "lon": "-64.7",
                        "coordinate_source": "test_gps.csv; timestamp match",
                    }
                )

            records = collect_photos(
                taglab_root,
                coordinate_root,
                photo_root,
                photo_base_url=None,
                gps_overrides_path=override_path,
            )
            report = build_bundle(output_dir, records)

            self.assertEqual(report["photo_count"], 3)
            self.assertEqual(report["geotagged_photo_count"], 2)
            self.assertEqual(report["missing_gps_photo_count"], 1)
            self.assertEqual(report["coordinate_match_counts"]["track_timestamp"], 1)
            self.assertTrue((output_dir / "photos/owner/survey_1/P1.JPG").is_file())
            photos = json.loads((output_dir / "photos.json").read_text(encoding="utf-8"))
            self.assertEqual(photos[0]["classes"], ["DLAB", "ORBI"])
            self.assertEqual(photos[0]["substrates"], ["R"])
            self.assertEqual(photos[1]["coordinate_match"], "track_timestamp")
            self.assertEqual(photos[1]["coordinate_source"], "test_gps.csv; timestamp match")
            self.assertIsNone(photos[2]["lat"])
            geojson = json.loads(
                (output_dir / "photo_points.geojson").read_text(encoding="utf-8")
            )
            self.assertEqual(len(geojson["features"]), 2)
            self.assertEqual(geojson["features"][0]["properties"]["substrates"], ["R"])
            self.assertEqual(
                geojson["features"][0]["geometry"]["coordinates"], [-64.6, 18.3]
            )
            self.assertEqual(
                geojson["features"][1]["geometry"]["coordinates"], [-64.7, 18.4]
            )
            with (output_dir / "photo_annotations.csv").open(
                newline="", encoding="utf-8"
            ) as file:
                annotations = list(csv.DictReader(file))
            self.assertEqual({row["class"] for row in annotations}, {"DLAB", "ORBI", "PHAM"})
            dlab_row = next(row for row in annotations if row["class"] == "DLAB")
            orbi_row = next(row for row in annotations if row["class"] == "ORBI")
            self.assertEqual(dlab_row["substrate"], "R")
            self.assertEqual(dlab_row["notes"], "")
            self.assertEqual(orbi_row["substrate"], "")
            self.assertEqual(orbi_row["notes"], "same genet")


if __name__ == "__main__":
    unittest.main()
