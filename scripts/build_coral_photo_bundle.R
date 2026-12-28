#!/usr/bin/env Rscript

suppressPackageStartupMessages(library(jsonlite))

`%||%` <- function(left, right) {
  if (is.null(left) || length(left) == 0) right else left
}

script_arg <- grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)
script_path <- if (length(script_arg)) sub("^--file=", "", script_arg[[1]]) else
  file.path(getwd(), "scripts", "build_coral_photo_bundle.R")
project_root <- normalizePath(dirname(dirname(normalizePath(script_path, mustWork = FALSE))), mustWork = FALSE)
workspace_root <- dirname(project_root)

default_taglab_root <- file.path(workspace_root, "photo_processing", "taglab_projects")
default_coordinates_root <- file.path(workspace_root, "photo_processing", "data", "cleaned_coordinates")
default_master_csv <- file.path(workspace_root, "photo_processing", "data", "master_taglab_data.csv")
default_photo_root <- normalizePath(file.path(workspace_root, "..", "camera_offloads"), mustWork = FALSE)
default_output_dir <- file.path(project_root, "coral_photo_bundle")
default_gps_overrides <- file.path(project_root, "gps_coordinate_overrides.csv")

class_groups <- c(
  DLAB = "DLAB", CNAT = "CNAT", OANN = "ORBI", OFAV = "ORBI", OFRA = "ORBI",
  PSTR = "Pseudodiploria strigosa", PCLI = "Pseudodiploria clivosa",
  MCAV = "MCAV", MMEA = "MMEA",
  DCYL = "DCYL", DSTO = "DSTO", MLAM = "Mycetophyllia", MYCE = "Mycetophyllia",
  SCUB = "Scolymia", SLAC = "Scolymia", EFAS = "EFAS", ACER = "Acropora",
  APAL = "Acropora", RACR = "Acroporidae recruit", ORBI = "ORBI",
  RMEA = "Meandrinidae recruit", PHAM = "PHAM"
)
target_classes <- names(class_groups)
substrate_codes <- c("R", "U", "M", "D", "MD", "S", "B", "DS")
coordinate_suffix <- "_photo_coordinates"
output_marker <- ".coral-photo-bundle"

annotation_fields <- c(
  "project_folder", "photo_filename", "photo_path", "class", "taxon_group",
  "annotation_type", "colony_id", "substrate", "notes", "area_cm2",
  "perimeter_cm", "length_cm", "width_cm", "lat", "lon",
  "coordinate_match", "coordinate_source"
)

normalize_key <- function(value) {
  gsub("[^a-z0-9]", "", tolower(gsub("[[:punct:][:space:]]", "", value)))
}

discover_project_jsons <- function(taglab_root) {
  paths <- list.files(taglab_root, pattern = "\\.json$", recursive = TRUE, full.names = TRUE)
  keep <- !basename(paths) %in% c("coral_dictionary.json", "template_project.json")
  keep <- keep & !grepl("backup", basename(paths), ignore.case = TRUE)
  keep <- keep & !grepl("/backups(?:/|$)", paths, ignore.case = TRUE)
  sort(paths[keep])
}

coordinate_file_for_project <- function(project_name, coordinates_root) {
  paths <- list.files(coordinates_root, pattern = paste0(coordinate_suffix, "\\.csv$"),
                       recursive = TRUE, full.names = TRUE)
  exact <- paths[vapply(paths, function(path) {
    stem <- tools::file_path_sans_ext(basename(path))
    stem <- substr(stem, 1, nchar(stem) - nchar(coordinate_suffix))
    tolower(stem) == tolower(project_name)
  }, logical(1))]
  if (length(exact) == 1) return(normalizePath(exact, mustWork = TRUE))
  if (length(exact) > 1) stop("Multiple exact coordinate files match project")

  normalized <- paths[vapply(paths, function(path) {
    stem <- tools::file_path_sans_ext(basename(path))
    stem <- substr(stem, 1, nchar(stem) - nchar(coordinate_suffix))
    normalize_key(stem) == normalize_key(project_name)
  }, logical(1))]
  if (length(normalized) > 1) stop("Multiple coordinate files match project")
  if (length(normalized) == 1) normalizePath(normalized, mustWork = TRUE) else NULL
}

read_coordinate_file <- function(path) {
  frame <- read.csv(path, stringsAsFactors = FALSE, check.names = FALSE, fileEncoding = "UTF-8-BOM")
  names(frame) <- trimws(names(frame))
  lower_names <- tolower(names(frame))
  if (!all(c("filename", "lat", "lon") %in% lower_names)) {
    stop("Coordinate file is missing required columns: ", path)
  }
  filename_col <- names(frame)[match("filename", lower_names)]
  lat_col <- names(frame)[match("lat", lower_names)]
  lon_col <- names(frame)[match("lon", lower_names)]
  coordinates <- list()
  if (nrow(frame) == 0) return(coordinates)
  for (i in seq_len(nrow(frame))) {
    filename <- trimws(as.character(frame[[filename_col]][i]))
    latitude_text <- trimws(as.character(frame[[lat_col]][i]))
    longitude_text <- trimws(as.character(frame[[lon_col]][i]))
    if (!nzchar(filename) || !nzchar(latitude_text) || !nzchar(longitude_text)) next
    latitude <- suppressWarnings(as.numeric(latitude_text))
    longitude <- suppressWarnings(as.numeric(longitude_text))
    if (is.na(latitude) || is.na(longitude)) stop("Invalid GPS coordinates in ", path, " at row ", i + 1)
    if (latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180) {
      stop("GPS coordinates out of range in ", path, " at row ", i + 1)
    }
    key <- tolower(tools::file_path_sans_ext(filename))
    value <- c(latitude, longitude, basename(path))
    if (!is.null(coordinates[[key]]) && !identical(as.numeric(coordinates[[key]][1:2]), c(latitude, longitude))) {
      stop("Conflicting GPS coordinates for ", filename)
    }
    coordinates[[key]] <- value
  }
  coordinates
}

load_project_coordinates <- function(project_name, coordinates_root) {
  path <- coordinate_file_for_project(project_name, coordinates_root)
  if (is.null(path)) list() else read_coordinate_file(path)
}

load_unique_photo_coordinates <- function(coordinates_root) {
  candidates <- list()
  sources <- list()
  paths <- list.files(coordinates_root, pattern = paste0(coordinate_suffix, "\\.csv$"),
                       recursive = TRUE, full.names = TRUE)
  for (path in paths) {
    coordinates <- read_coordinate_file(path)
    for (key in names(coordinates)) {
      location <- as.character(coordinates[[key]][1:2])
      candidates[[key]] <- unique(c(candidates[[key]] %||% character(), paste(location, collapse = "\034")))
      sources[[key]] <- unique(c(sources[[key]] %||% character(), basename(path)))
    }
  }
  result <- list()
  for (key in names(candidates)) {
    if (length(candidates[[key]]) == 1) {
      parts <- strsplit(candidates[[key]], "\034", fixed = TRUE)[[1]]
      result[[key]] <- c(as.numeric(parts[1]), as.numeric(parts[2]), paste(sort(sources[[key]]), collapse = ", "))
    }
  }
  result
}

load_gps_overrides <- function(path) {
  if (is.null(path) || !file.exists(path)) return(list())
  frame <- read.csv(path, stringsAsFactors = FALSE, check.names = FALSE, fileEncoding = "UTF-8-BOM")
  names(frame) <- trimws(names(frame))
  lower_names <- tolower(names(frame))
  required <- c("project_folder", "photo_filename", "lat", "lon", "coordinate_source")
  if (!all(required %in% lower_names)) stop("GPS override file is missing required columns")
  cols <- setNames(names(frame)[match(required, lower_names)], required)
  overrides <- list()
  for (i in seq_len(nrow(frame))) {
    project_folder <- trimws(as.character(frame[[cols[["project_folder"]]]][i]))
    filename <- trimws(as.character(frame[[cols[["photo_filename"]]]][i]))
    latitude_text <- trimws(as.character(frame[[cols[["lat"]]]][i]))
    longitude_text <- trimws(as.character(frame[[cols[["lon"]]]][i]))
    source <- trimws(as.character(frame[[cols[["coordinate_source"]]]][i]))
    if (!all(nzchar(c(project_folder, filename, latitude_text, longitude_text, source)))) {
      stop("Incomplete GPS override at row ", i + 1)
    }
    latitude <- suppressWarnings(as.numeric(latitude_text))
    longitude <- suppressWarnings(as.numeric(longitude_text))
    if (is.na(latitude) || is.na(longitude)) stop("Invalid GPS override at row ", i + 1)
    if (latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180) {
      stop("GPS override out of range at row ", i + 1)
    }
    key <- paste0(tolower(project_folder), "\034", tolower(tools::file_path_sans_ext(filename)))
    if (!is.null(overrides[[key]])) stop("Duplicate GPS override")
    overrides[[key]] <- c(latitude, longitude, source)
  }
  overrides
}

measurement_values <- function(annotation, annotation_type, px_to_mm) {
  area <- if (annotation_type == "region") suppressWarnings(as.numeric(annotation$area %||% 0)) else 0
  perimeter <- if (annotation_type == "region") suppressWarnings(as.numeric(annotation$perimeter %||% 0)) else 0
  bbox <- if (annotation_type == "region") annotation$bbox else NULL
  area_cm2 <- round(if (is.na(area)) 0 else area * px_to_mm^2 / 100, 3)
  perimeter_cm <- round(if (is.na(perimeter)) 0 else perimeter * px_to_mm / 10, 3)
  length_cm <- width_cm <- 0
  if (is.numeric(bbox) && length(bbox) == 4) {
    length_cm <- round(max(bbox[3], bbox[4]) * px_to_mm / 10, 3)
    width_cm <- round(min(bbox[3], bbox[4]) * px_to_mm / 10, 3)
  }
  c(area_cm2, perimeter_cm, length_cm, width_cm)
}

selected_annotations <- function(image) {
  px_to_mm <- suppressWarnings(as.numeric(image$map_px_to_mm_factor %||% 1))
  if (is.na(px_to_mm)) px_to_mm <- 1
  annotations <- image$annotations %||% list()
  selected <- list()
  sets <- list(
    region = annotations$regions %||% list(),
    point = annotations$points %||% list()
  )
  for (annotation_type in names(sets)) {
    items <- sets[[annotation_type]]
    if (!is.list(items)) items <- list(items)
    for (annotation in items) {
      if (!is.list(annotation)) next
      class_field <- if (annotation_type == "region") "class name" else "Class"
      class_name <- toupper(trimws(as.character(annotation[[class_field]] %||% "")))
      if (!class_name %in% target_classes) next
      measurements <- measurement_values(annotation, annotation_type, px_to_mm)
      raw_note <- trimws(as.character(
        if (annotation_type == "region") annotation$note %||% "" else annotation$Note %||% ""
      ))
      substrate <- toupper(raw_note)
      if (!substrate %in% substrate_codes) substrate <- ""
      selected[[length(selected) + 1]] <- list(
        class = class_name,
        taxon_group = unname(class_groups[[class_name]]),
        annotation_type = annotation_type,
        colony_id = as.character(
          if (annotation_type == "region") annotation$id %||% "" else annotation$Id %||% ""
        ),
        substrate = substrate,
        notes = if (nzchar(raw_note) && !substrate %in% substrate_codes) raw_note else "",
        area_cm2 = measurements[1],
        perimeter_cm = measurements[2],
        length_cm = measurements[3],
        width_cm = measurements[4]
      )
    }
  }
  selected
}

load_master_annotations <- function(path) {
  frame <- read.csv(path, stringsAsFactors = FALSE, check.names = FALSE,
                    fileEncoding = "UTF-8-BOM")
  names(frame) <- trimws(names(frame))
  lower_names <- tolower(names(frame))
  required <- c("photo_filename", "class")
  if (!all(required %in% lower_names)) {
    stop("Master CSV is missing required columns: ", paste(setdiff(required, lower_names), collapse = ", "))
  }
  has_project_folder <- "project_folder" %in% lower_names
  has_split_project <- all(c("bay", "taglab_project") %in% lower_names)
  if (!has_project_folder && !has_split_project) {
    stop("Master CSV needs project_folder or both bay and taglab_project columns")
  }

  value_at <- function(row, field) {
    index <- match(field, lower_names)
    if (is.na(index)) return("")
    value <- as.character(frame[[index]][row])
    if (is.na(value)) "" else trimws(value)
  }
  number_at <- function(row, field) {
    raw_value <- value_at(row, field)
    if (!nzchar(raw_value)) return(0)
    value <- suppressWarnings(as.numeric(raw_value))
    if (is.na(value)) stop("Invalid ", field, " in master CSV at row ", row + 1)
    round(value, 3)
  }

  annotations <- list()
  if (!nrow(frame)) return(annotations)
  for (i in seq_len(nrow(frame))) {
    project_folder <- value_at(i, "project_folder")
    if (!nzchar(project_folder) && has_split_project) {
      project_folder <- paste(value_at(i, "bay"), value_at(i, "taglab_project"), sep = "/")
    }
    filename <- value_at(i, "photo_filename")
    class_name <- toupper(value_at(i, "class"))
    if (!nzchar(project_folder) || !nzchar(filename) || !class_name %in% target_classes) next

    raw_substrate <- toupper(value_at(i, "substrate"))
    substrate <- if (raw_substrate %in% substrate_codes) raw_substrate else ""
    note_values <- c(
      if (nzchar(raw_substrate) && !raw_substrate %in% substrate_codes) raw_substrate,
      value_at(i, "notes")
    )
    notes <- paste(note_values[nzchar(note_values)], collapse = "; ")

    project_path <- safe_project_path(project_folder)
    photo_stem <- tolower(tools::file_path_sans_ext(basename(filename)))
    key <- paste0(tolower(project_path), "\034", photo_stem)
    annotation <- list(
      class = class_name,
      taxon_group = unname(class_groups[[class_name]]),
      annotation_type = value_at(i, "annotation_type"),
      colony_id = value_at(i, "colony_id"),
      substrate = substrate,
      notes = notes,
      area_cm2 = number_at(i, "area_cm2"),
      perimeter_cm = number_at(i, "perimeter_cm"),
      length_cm = number_at(i, "length_cm"),
      width_cm = number_at(i, "width_cm")
    )
    annotations[[key]] <- c(annotations[[key]] %||% list(), list(annotation))
  }
  annotations
}

source_image_for <- function(image, photo_root) {
  channels <- image$channels %||% list()
  rgb <- Filter(function(channel) {
    is.list(channel) && tolower(as.character(channel$type %||% "")) == "rgb"
  }, channels)
  channel <- if (length(rgb)) rgb[[1]] else if (length(channels)) channels[[1]] else NULL
  if (is.null(channel) || is.null(channel$filename)) stop("Image has no source channel")
  source <- path.expand(as.character(channel$filename))
  if (file.exists(source)) return(normalizePath(source, mustWork = TRUE))
  if (!is.null(photo_root)) {
    parts <- strsplit(source, "/+", perl = TRUE)[[1]]
    indexes <- grep("camera_offloads", parts, ignore.case = TRUE)
    if (length(indexes)) {
      candidate <- file.path(photo_root, paste(parts[(indexes[length(indexes)] + 1):length(parts)], collapse = "/"))
    } else if (!grepl("^/", source)) {
      candidate <- file.path(photo_root, source)
    } else {
      candidate <- file.path(photo_root, basename(source))
    }
    if (file.exists(candidate)) return(normalizePath(candidate, mustWork = TRUE))
  }
  stop("Source photo not found: ", source)
}

safe_project_path <- function(project_folder) {
  if (grepl("^/|(^|/)\\.\\.(/|$)", project_folder) || !nzchar(project_folder)) {
    stop("Unsafe TagLab project path")
  }
  gsub("^/+", "", project_folder)
}

photo_source_url <- function(photo_path, photo_base_url) {
  if (is.null(photo_base_url) || !nzchar(photo_base_url)) return(photo_path)
  paste0(sub("/+$", "", photo_base_url), "/", utils::URLencode(photo_path, reserved = TRUE))
}

collect_photos <- function(taglab_root, coordinates_root, photo_root, photo_base_url = NULL,
                           gps_overrides_path = NULL, master_csv_path = default_master_csv) {
  if (!dir.exists(taglab_root)) stop("TagLab project root not found")
  if (!dir.exists(coordinates_root)) stop("Coordinate root not found")
  if (!file.exists(master_csv_path)) stop("Master CSV not found: ", master_csv_path)
  project_jsons <- discover_project_jsons(taglab_root)
  if (!length(project_jsons)) stop("No TagLab project JSON files found")
  master_annotations <- load_master_annotations(master_csv_path)
  unique_coordinates <- load_unique_photo_coordinates(coordinates_root)
  gps_overrides <- load_gps_overrides(gps_overrides_path)
  records <- list()
  destinations <- list()

  for (project_json in project_jsons) {
    project_folder <- substring(dirname(project_json), nchar(taglab_root) + 2)
    project_path <- safe_project_path(project_folder)
    project_name <- basename(dirname(project_json))
    coordinates <- load_project_coordinates(project_name, coordinates_root)
    project <- fromJSON(project_json, simplifyVector = FALSE)
    for (image in project$images %||% list()) {
      if (!is.list(image)) next
      image_name <- image$name %||% ""
      annotation_key <- paste0(
        tolower(project_path), "\034",
        tolower(tools::file_path_sans_ext(basename(image_name)))
      )
      annotations <- master_annotations[[annotation_key]] %||% list()
      if (!length(annotations)) next
      source <- source_image_for(image, photo_root)
      filename <- basename(source)
      photo_stem <- tolower(tools::file_path_sans_ext(image$name %||% filename))
      override_key <- paste0(tolower(project_path), "\034", photo_stem)
      coordinate <- gps_overrides[[override_key]]
      coordinate_match <- if (!is.null(coordinate)) "track_timestamp" else "project"
      if (is.null(coordinate)) {
        coordinate <- coordinates[[photo_stem]]
        if (is.null(coordinate)) coordinate <- coordinates[[tolower(tools::file_path_sans_ext(filename))]]
      }
      if (is.null(coordinate)) {
        coordinate <- unique_coordinates[[photo_stem]]
        if (is.null(coordinate)) coordinate <- unique_coordinates[[tolower(tools::file_path_sans_ext(filename))]]
        coordinate_match <- if (is.null(coordinate)) "missing" else "unique_filename"
      }
      relative_photo_path <- file.path("photos", project_path, filename)
      relative_photo_path <- gsub("\\\\", "/", relative_photo_path)
      if (!is.null(destinations[[relative_photo_path]]) &&
          destinations[[relative_photo_path]] != source) {
        stop("Multiple source photos map to output path ", relative_photo_path)
      }
      destinations[[relative_photo_path]] <- source
      records[[length(records) + 1]] <- list(
        project_folder = project_folder,
        photo_filename = filename,
        photo_path = relative_photo_path,
        source = source,
        classes = sort(unique(vapply(annotations, `[[`, character(1), "class"))),
        taxa = sort(unique(vapply(annotations, `[[`, character(1), "taxon_group"))),
        substrates = sort(unique(vapply(
          Filter(function(row) nzchar(row$substrate), annotations),
          `[[`, character(1), "substrate"
        ))),
        annotations = annotations,
        lat = if (is.null(coordinate)) NULL else as.numeric(coordinate[1]),
        lon = if (is.null(coordinate)) NULL else as.numeric(coordinate[2]),
        coordinate_match = coordinate_match,
        coordinate_source = if (is.null(coordinate)) "" else as.character(coordinate[3]),
        src = photo_source_url(relative_photo_path, photo_base_url)
      )
    }
  }
  records <- records[order(
    vapply(records, function(row) tolower(row$project_folder), character(1)),
    vapply(records, function(row) tolower(row$photo_filename), character(1))
  )]
  Filter(function(record) !is.null(record$lat) && !is.null(record$lon), records)
}

write_json <- function(path, value) {
  jsonlite::write_json(value, path, pretty = TRUE, auto_unbox = TRUE, null = "null")
}

build_bundle <- function(output_dir, records, replace_existing = FALSE) {
  output_dir <- normalizePath(output_dir, mustWork = FALSE)
  if (dir.exists(output_dir) && !replace_existing) stop("Output directory already exists")
  if (dir.exists(output_dir) && !file.exists(file.path(output_dir, output_marker))) {
    stop("Refusing to replace unmarked directory")
  }
  if (!length(records)) stop("No photos matched the selected TagLab annotation classes")
  dir.create(dirname(output_dir), recursive = TRUE, showWarnings = FALSE)
  staging_dir <- tempfile(paste0(".", basename(output_dir), "-building-"), tmpdir = dirname(output_dir))
  dir.create(staging_dir)

  on.exit(if (dir.exists(staging_dir)) unlink(staging_dir, recursive = TRUE), add = TRUE)

  dir.create(file.path(staging_dir, "photos"), recursive = TRUE)
  annotation_rows <- list()
  class_counts <- setNames(rep(0L, length(target_classes)), target_classes)
  features <- list()
  photo_records <- list()
  copied_bytes <- 0

  for (record in records) {
    destination <- file.path(staging_dir, record$photo_path)
    dir.create(dirname(destination), recursive = TRUE, showWarnings = FALSE)
    if (!file.copy(record$source, destination, overwrite = TRUE)) stop("Failed to copy photo")
    copied_bytes <- copied_bytes + file.info(destination)$size
    photo <- list(
      src = record$src, photo_path = record$photo_path, filename = record$photo_filename,
      project = record$project_folder, classes = record$classes, taxa = record$taxa,
      substrates = record$substrates, annotation_count = length(record$annotations),
      lat = record$lat, lon = record$lon,
      coordinate_match = record$coordinate_match,
      coordinate_source = record$coordinate_source
    )
    photo_records[[length(photo_records) + 1]] <- photo

    for (annotation in record$annotations) {
      class_counts[[annotation$class]] <- class_counts[[annotation$class]] + 1L
      annotation_rows[[length(annotation_rows) + 1]] <- c(
        list(
          project_folder = record$project_folder,
          photo_filename = record$photo_filename,
          photo_path = record$photo_path
        ),
        annotation,
        list(
          lat = if (is.null(record$lat)) "" else record$lat,
          lon = if (is.null(record$lon)) "" else record$lon,
          coordinate_match = record$coordinate_match,
          coordinate_source = record$coordinate_source
        )
      )
    }
    if (!is.null(record$lat) && !is.null(record$lon)) {
      features[[length(features) + 1]] <- list(
        type = "Feature",
        properties = list(
          src = record$src, photo_path = record$photo_path,
          filename = record$photo_filename, project = record$project_folder,
          classes = record$classes, taxa = record$taxa, substrates = record$substrates,
          annotation_count = length(record$annotations),
          coordinate_match = record$coordinate_match,
          coordinate_source = record$coordinate_source
        ),
        geometry = list(type = "Point", coordinates = c(record$lon, record$lat))
      )
    }
  }

  annotation_frame <- as.data.frame(
    do.call(rbind, lapply(annotation_rows, function(row) {
      as.data.frame(lapply(setNames(annotation_fields, annotation_fields), function(field) {
        value <- row[[field]]
        if (is.null(value)) "" else if (is.numeric(value)) value else as.character(value)
      }), stringsAsFactors = FALSE)
    })),
    stringsAsFactors = FALSE
  )
  write.csv(annotation_frame, file.path(staging_dir, "photo_annotations.csv"),
            row.names = FALSE, na = "", fileEncoding = "UTF-8")
  write_json(file.path(staging_dir, "photos.json"), photo_records)
  write_json(file.path(staging_dir, "photo_points.geojson"),
             list(type = "FeatureCollection", features = features))

  missing_gps <- lapply(Filter(function(record) is.null(record$lat) || is.null(record$lon), records),
                        function(record) list(
                          project_folder = record$project_folder,
                          photo_filename = record$photo_filename,
                          photo_path = record$photo_path,
                          classes = record$classes
                        ))
  coordinate_counts <- table(vapply(records, `[[`, character(1), "coordinate_match"))
  report <- list(
    built_at_utc = format(Sys.time(), tz = "UTC", usetz = TRUE),
    photo_count = length(records),
    annotation_count = length(annotation_rows),
    geotagged_photo_count = length(features),
    missing_gps_photo_count = length(missing_gps),
    copied_photo_bytes = as.numeric(copied_bytes),
    coordinate_match_counts = as.list(setNames(as.integer(coordinate_counts), names(coordinate_counts))),
    class_annotation_counts = as.list(class_counts),
    missing_gps_photos = missing_gps
  )
  write_json(file.path(staging_dir, "build_report.json"), report)
  writeLines("Generated by scripts/build_coral_photo_bundle.R", file.path(staging_dir, output_marker))

  if (dir.exists(output_dir)) {
    backup_dir <- paste0(output_dir, ".previous")
    if (dir.exists(backup_dir)) unlink(backup_dir, recursive = TRUE)
    if (!file.rename(output_dir, backup_dir)) stop("Failed to move existing output")
  } else backup_dir <- NULL
  if (!file.rename(staging_dir, output_dir)) {
    if (!is.null(backup_dir)) file.rename(backup_dir, output_dir)
    stop("Failed to install output bundle")
  }
  if (!is.null(backup_dir) && dir.exists(backup_dir)) unlink(backup_dir, recursive = TRUE)
  report
}

parse_args <- function() {
  args <- commandArgs(trailingOnly = TRUE)
  values <- list(
    `taglab-root` = default_taglab_root,
    `coordinates-root` = default_coordinates_root,
    `master-csv` = default_master_csv,
    `photo-root` = default_photo_root,
    `output-dir` = default_output_dir,
    `gps-overrides` = default_gps_overrides,
    `photo-base-url` = NULL,
    replace = FALSE
  )
  i <- 1
  while (i <= length(args)) {
    arg <- args[i]
    if (arg == "--replace") values$replace <- TRUE
    else if (arg %in% c("--taglab-root", "--coordinates-root", "--master-csv", "--photo-root",
                       "--output-dir", "--gps-overrides", "--photo-base-url")) {
      key <- sub("^--", "", arg)
      i <- i + 1
      if (i > length(args)) stop("Missing value for ", arg)
      values[[key]] <- args[i]
    } else stop("Unknown argument: ", arg)
    i <- i + 1
  }
  values
}

if (sys.nframe() == 0) {
  args <- parse_args()
  records <- collect_photos(
    normalizePath(args$`taglab-root`, mustWork = TRUE),
    normalizePath(args$`coordinates-root`, mustWork = TRUE),
    if (nzchar(args$`photo-root`)) normalizePath(args$`photo-root`, mustWork = FALSE) else NULL,
    args$`photo-base-url`,
    if (nzchar(args$`gps-overrides`)) normalizePath(args$`gps-overrides`, mustWork = FALSE) else NULL,
    normalizePath(args$`master-csv`, mustWork = TRUE)
  )
  report <- build_bundle(normalizePath(args$`output-dir`, mustWork = FALSE), records,
                         replace_existing = args$replace)
  cat(sprintf("Built %d photos (%d with GPS, %d missing GPS) in %s\n",
              report$photo_count, report$geotagged_photo_count,
              report$missing_gps_photo_count,
              normalizePath(args$`output-dir`, mustWork = FALSE)))
  cat(sprintf("Copied %s photo bytes\n", format(report$copied_photo_bytes, big.mark = ",")))
}
