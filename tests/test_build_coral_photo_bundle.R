#!/usr/bin/env Rscript

source(file.path(getwd(), "scripts", "build_coral_photo_bundle.R"))

expect_equal <- function(actual, expected) {
  equal <- identical(actual, expected)
  if (!equal && is.atomic(actual) && is.atomic(expected)) {
    equal <- length(actual) == length(expected) &&
      isTRUE(all(unname(actual) == unname(expected)))
  }
  if (!equal) stop("Expected ", deparse(expected), " but got ", deparse(actual))
}
expect_true <- function(value) if (!isTRUE(value)) stop("Expected TRUE")

image <- list(
  map_px_to_mm_factor = "1",
  annotations = list(
    regions = list(
      list(`class name` = "myce", id = 2, area = 100, note = "r"),
      list(`class name` = "RACR", id = 3),
      list(`class name` = "SSID", id = 4)
    ),
    points = list(list(Class = "scub", Id = 5, Note = "same genet"))
  )
)
annotations <- selected_annotations(image)
expect_equal(sort(unique(vapply(annotations, `[[`, character(1), "class"))), c("MYCE", "RACR", "SCUB"))
expect_equal(sort(unique(vapply(annotations, `[[`, character(1), "taxon_group"))),
             c("Acroporidae recruit", "Mycetophyllia", "Scolymia"))
expect_equal(sort(unique(vapply(annotations, `[[`, character(1), "substrate"))), c("", "R"))
expect_equal(unname(class_groups[c("PSTR", "PCLI", "RMEA")]),
             c("Pseudodiploria strigosa", "Pseudodiploria clivosa", "Meandrinidae recruit"))

root <- tempfile("coral-r-test")
dir.create(root)
taglab_root <- file.path(root, "taglab_projects")
project_dir <- file.path(taglab_root, "owner", "survey_1")
coordinate_root <- file.path(root, "coordinates")
photo_root <- file.path(root, "camera_offloads")
master_csv <- file.path(root, "master_taglab_data.csv")
dir.create(project_dir, recursive = TRUE)
dir.create(coordinate_root)

source_a <- file.path(photo_root, "owner", "survey_1", "P1.JPG")
source_b <- file.path(photo_root, "owner", "survey_1", "P2.JPG")
source_c <- file.path(photo_root, "owner", "survey_1", "P3.JPG")
dir.create(dirname(source_a), recursive = TRUE)
writeBin(charToRaw("photo one"), source_a)
writeBin(charToRaw("photo two"), source_b)
writeBin(charToRaw("photo three"), source_c)

project <- list(images = list(
  list(name = "P1", channels = list(list(filename = source_a, type = "RGB")),
       annotations = list(
         regions = list(list(`class name` = "DLAB", id = 7, area = 100, note = "R"),
                        list(`class name` = "SSID", id = 8)),
         points = list(list(Class = "ORBI", Id = 9, Note = "same genet"))
       )),
  list(name = "P2", channels = list(list(filename = source_b, type = "RGB")),
       annotations = list(regions = list(list(`class name` = "PHAM", id = 10)), points = list())),
  list(name = "P3", channels = list(list(filename = source_c, type = "RGB")),
       annotations = list(regions = list(list(`class name` = "PHAM", id = 11)), points = list()))
))
write_json(file.path(project_dir, "survey_1.json"), project)
write.csv(data.frame(filename = "P1", lat = 18.3, lon = -64.6),
          file.path(coordinate_root, "survey_1_photo_coordinates.csv"), row.names = FALSE)
write.csv(data.frame(
  bay = c("owner", "owner", "owner", "owner"),
  taglab_project = rep("survey_1", 4),
  photo_filename = c("P1", "P1", "P2", "P3"),
  colony_id = c("7", "9", "10", "11"),
  class = c("DLAB", "ORBI", "PHAM", "PHAM"),
  substrate = c("M2", "", "", ""),
  notes = c("", "same genet", "", ""),
  area_cm2 = c(1, 0, 0, 0),
  perimeter_cm = c(3, 0, 0, 0),
  length_cm = c(2, 0, 0, 0),
  width_cm = c(1, 0, 0, 0)
), master_csv, row.names = FALSE)
override_path <- file.path(root, "gps_coordinate_overrides.csv")
write.csv(data.frame(
  project_folder = "owner/survey_1", photo_filename = "P2.JPG",
  lat = 18.4, lon = -64.7,
  coordinate_source = "test_gps.csv; timestamp match"
), override_path, row.names = FALSE)

records <- collect_photos(taglab_root, coordinate_root, photo_root,
                          gps_overrides_path = override_path,
                          master_csv_path = master_csv)
output_dir <- file.path(root, "bundle")
report <- build_bundle(output_dir, records)
expect_equal(report$photo_count, 2)
expect_equal(report$geotagged_photo_count, 2)
expect_equal(report$missing_gps_photo_count, 0)
expect_true(file.exists(file.path(output_dir, "photos", "owner", "survey_1", "P1.JPG")))
photos <- fromJSON(file.path(output_dir, "photos.json"), simplifyVector = FALSE)
expect_equal(length(photos), 2)
expect_equal(sort(unlist(photos[[1]]$classes)), c("DLAB", "ORBI"))
expect_equal(unlist(photos[[1]]$substrates), "M2")
annotations <- read.csv(file.path(output_dir, "photo_annotations.csv"),
                        stringsAsFactors = FALSE, check.names = FALSE)
expect_equal(annotations$substrate[annotations$class == "DLAB"], "M2")
expect_equal(annotations$area_cm2[annotations$class == "DLAB"], 1)
expect_equal(annotations$notes[annotations$class == "ORBI"], "same genet")
geojson <- fromJSON(file.path(output_dir, "photo_points.geojson"), simplifyVector = FALSE)
expect_equal(length(geojson$features), 2)
expect_equal(unlist(geojson$features[[1]]$geometry$coordinates), c(-64.6, 18.3))
expect_true(!file.exists(file.path(output_dir, "photos", "owner", "survey_1", "P3.JPG")))

unlink(root, recursive = TRUE)
cat("R bundle tests passed\n")
