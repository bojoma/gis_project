const PHOTO_DATA_URL = "coral_photo_bundle/photos.json";
const MAP_DATA_URL = "coral_photo_bundle/photo_points.geojson";
const PAGE_SIZE = 60;

const SUBSTRATE_LABELS = {
  R: "On root",
  U: "Under mangrove prop roots",
  M: "Under living canopy",
  D: "Under dead mangroves",
  MD: "Within 1 m of dead mangrove canopy",
  S: "Along rocky shoreline",
  B: "More than 1 m from shoreline",
  DS: "Dead mangroves at shoreline",
};

const TAXON_LABELS = {
  ACER: "Acropora cervicornis",
  APAL: "Acropora palmata",
  CNAT: "Colpophyllia natans",
  DCYL: "Dendrogyra cylindrus",
  DLAB: "Diploria labyrinthiformis",
  DSTO: "Dichocoenia stokesii",
  EFAS: "Eusmilia fastigiata",
  MCAV: "Montastraea cavernosa",
  MLAM: "Mycetophyllia lamarckiana",
  MMEA: "Meandrina meandrites",
  MYCE: "Mycetophyllia spp.",
  OANN: "Orbicella annularis",
  OFAV: "Orbicella faveolata",
  OFRA: "Orbicella franksi",
  ORBI: "Orbicella spp.",
  PCLI: "Pseudodiploria clivosa",
  PHAM: "Phyllangia americana",
  PSTR: "Pseudodiploria strigosa",
  RACR: "Acroporidae recruit",
  RMEA: "Meandrinidae recruit",
  SCUB: "Scolymia cubensis",
  SLAC: "Scolymia lacera",
  Acropora: "Acropora spp.",
  "Acroporidae recruit": "Acroporidae recruit",
  "Meandrinidae recruit": "Meandrinidae recruit",
  Mycetophyllia: "Mycetophyllia spp.",
  Pseudodiploria: "Pseudodiploria spp.",
  Scolymia: "Scolymia spp.",
};

const elements = {
  taxonFilter: document.querySelector("#taxon-filter"),
  substrateFilter: document.querySelector("#substrate-filter"),
  clearFilters: document.querySelector("#clear-filters"),
  totalPhotos: document.querySelector("#total-photos"),
  taxonCount: document.querySelector("#taxon-count"),
  mapCount: document.querySelector("#map-count"),
  galleryCount: document.querySelector("#gallery-count"),
  gallery: document.querySelector("#gallery"),
  emptyState: document.querySelector("#empty-state"),
  loadMore: document.querySelector("#load-more"),
  loadError: document.querySelector("#load-error"),
  dialog: document.querySelector("#photo-dialog"),
  dialogClose: document.querySelector("#dialog-close"),
  dialogImage: document.querySelector("#dialog-image"),
  dialogTaxa: document.querySelector("#dialog-taxa"),
};

let photos = [];
let photoFeatures = [];
let map;
let photoMarkers;
let visiblePhotos = [];
let renderedPhotoCount = 0;

function escapeHtml(value) {
  return String(value).replace(/[&<>"']/g, (character) => ({
    "&": "&amp;",
    "<": "&lt;",
    ">": "&gt;",
    '"': "&quot;",
    "'": "&#39;",
  })[character]);
}

function taxonLabel(taxon) {
  return TAXON_LABELS[taxon] || taxon;
}

function taxonPreviewLabel(taxon) {
  return taxonLabel(taxon).replace(/\bspp\.$/, "sp.");
}

function splitTaxonLabel(label) {
  const suffix = label.match(/\s+(?:spp\.|sp\.|recruit)$/i);
  return suffix
    ? [label.slice(0, -suffix[0].length), suffix[0]]
    : [label, ""];
}

function appendTaxonLabels(container, taxa) {
  taxa.forEach((taxon, index) => {
    if (index > 0) container.append(document.createTextNode(", "));
    const [scientificName, suffix] = splitTaxonLabel(taxonPreviewLabel(taxon));
    const italic = document.createElement("i");
    italic.textContent = scientificName;
    container.append(italic, document.createTextNode(suffix));
  });
}

function taxonLabelsHtml(taxa) {
  return taxa.map((taxon) => {
    const [scientificName, suffix] = splitTaxonLabel(taxonPreviewLabel(taxon));
    return `<i>${escapeHtml(scientificName)}</i>${escapeHtml(suffix)}`;
  }).join(", ");
}

function populateFilter(select, values, labelForValue = (value) => value) {
  const fragment = document.createDocumentFragment();
  for (const value of [...values].sort((a, b) => labelForValue(a).localeCompare(labelForValue(b)))) {
    const option = document.createElement("option");
    option.value = value;
    option.textContent = labelForValue(value);
    fragment.append(option);
  }
  select.append(fragment);
}

function currentFilters() {
  return {
    taxon: elements.taxonFilter.value,
    substrate: elements.substrateFilter.value,
  };
}

function matchesFilters(photo, filters) {
  if (filters.taxon && !photo.taxa.includes(filters.taxon)) return false;
  if (filters.substrate && !photo.substrates.includes(filters.substrate)) return false;
  return true;
}

function escapeList(values) {
  return values.map(escapeHtml).join(", ");
}

function popupHtml(properties) {
  const taxa = (properties.taxa || []).map(taxonPreviewLabel);
  return `
    <article class="photo-popup">
      <img src="${escapeHtml(properties.src)}" alt="Coral photo showing ${escapeList(taxa)}" loading="lazy">
      <p>${taxonLabelsHtml(properties.taxa || []) || "Taxa not recorded"}</p>
    </article>`;
}

function matchingFeatures(filters) {
  return photoFeatures.filter((feature) => {
    const properties = feature.properties;
    if (filters.taxon && !properties.taxa.includes(filters.taxon)) return false;
    if (filters.substrate && !properties.substrates.includes(filters.substrate)) return false;
    return true;
  });
}

function renderMap(filters) {
  const visibleFeatures = matchingFeatures(filters);
  photoMarkers.clearLayers();
  const markers = [];
  for (const feature of visibleFeatures) {
    const [longitude, latitude] = feature.geometry.coordinates;
    const marker = L.marker([latitude, longitude], {
      title: feature.properties.filename,
    });
    marker.bindPopup(popupHtml(feature.properties), { maxWidth: 360 });
    markers.push(marker);
  }
  photoMarkers.addLayers(markers);
  elements.mapCount.textContent = `${visibleFeatures.length} mapped of ${visiblePhotos.length} matching photos`;
}

function photoCard(photo) {
  const article = document.createElement("article");
  article.className = "photo-card";
  const button = document.createElement("button");
  button.type = "button";
  button.className = "photo-open";
  button.dataset.photoPath = photo.photo_path;
  const taxa = photo.taxa.map(taxonPreviewLabel).join(", ");
  button.setAttribute("aria-label", `View coral photo: ${taxa}`);

  const image = document.createElement("img");
  image.src = photo.src;
  image.alt = `Coral photo showing ${taxa}`;
  image.loading = "lazy";
  image.decoding = "async";
  button.append(image);

  const caption = document.createElement("div");
  caption.className = "photo-caption";
  const taxon = document.createElement("p");
  taxon.className = "taxon-label";
  appendTaxonLabels(taxon, photo.taxa);
  caption.append(taxon);
  article.append(button, caption);
  return article;
}

function renderMorePhotos() {
  const nextPhotos = visiblePhotos.slice(renderedPhotoCount, renderedPhotoCount + PAGE_SIZE);
  const fragment = document.createDocumentFragment();
  for (const photo of nextPhotos) fragment.append(photoCard(photo));
  elements.gallery.append(fragment);
  renderedPhotoCount += nextPhotos.length;
  elements.galleryCount.textContent = visiblePhotos.length === 0
    ? "0 photos"
    : `Showing ${renderedPhotoCount} of ${visiblePhotos.length} photos`;
  elements.loadMore.hidden = renderedPhotoCount >= visiblePhotos.length;
}

function render() {
  const filters = currentFilters();
  visiblePhotos = photos.filter((photo) => matchesFilters(photo, filters));
  renderedPhotoCount = 0;
  elements.gallery.replaceChildren();
  elements.emptyState.hidden = visiblePhotos.length > 0;
  renderMorePhotos();
  renderMap(filters);
}

function showPhoto(photo) {
  elements.dialogImage.src = photo.src;
  const taxa = photo.taxa.map(taxonPreviewLabel).join(", ");
  elements.dialogImage.alt = `Coral photo showing ${taxa}`;
  elements.dialogTaxa.replaceChildren();
  if (photo.taxa.length > 0) {
    appendTaxonLabels(elements.dialogTaxa, photo.taxa);
  } else {
    elements.dialogTaxa.textContent = "Taxa not recorded";
  }
  elements.dialog.showModal();
}

async function loadAtlas() {
  const [photosResponse, mapResponse] = await Promise.all([
    fetch(PHOTO_DATA_URL),
    fetch(MAP_DATA_URL),
  ]);
  if (!photosResponse.ok) {
    throw new Error(`Could not load photos.json (${photosResponse.status})`);
  }
  if (!mapResponse.ok) {
    throw new Error(`Could not load photo_points.geojson (${mapResponse.status})`);
  }
  photos = await photosResponse.json();
  const mapData = await mapResponse.json();
  photoFeatures = mapData.features;

  const taxa = new Set(photos.flatMap((photo) => photo.taxa));
  const substrates = new Set(photos.flatMap((photo) => photo.substrates));
  populateFilter(elements.taxonFilter, taxa, taxonLabel);
  populateFilter(elements.substrateFilter, substrates, (code) => SUBSTRATE_LABELS[code] || code);

  elements.totalPhotos.textContent = photos.length.toLocaleString();
  elements.taxonCount.textContent = taxa.size.toLocaleString();

  map = L.map("map", { preferCanvas: true });
  L.control.scale({
    position: "bottomleft",
    metric: true,
    imperial: false,
    maxWidth: 200,
  }).addTo(map);
  L.tileLayer(
    "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}",
    {
      attribution:
        "Tiles &copy; Esri — Source: Esri, Maxar, Earthstar Geographics, and the GIS User Community",
      maxNativeZoom: 19,
      maxZoom: 22,
    },
  ).addTo(map);
  photoMarkers = L.markerClusterGroup({
    chunkedLoading: true,
    maxClusterRadius: 42,
    showCoverageOnHover: false,
    spiderfyOnMaxZoom: true,
  }).addTo(map);

  if (photoFeatures.length > 0) {
    map.fitBounds(L.geoJSON(mapData).getBounds().pad(0.08), { maxZoom: 18 });
  }
  render();
}

for (const filter of [elements.taxonFilter, elements.substrateFilter]) {
  filter.addEventListener("change", render);
}
elements.clearFilters.addEventListener("click", () => {
  elements.taxonFilter.value = "";
  elements.substrateFilter.value = "";
  render();
});
elements.loadMore.addEventListener("click", renderMorePhotos);
elements.gallery.addEventListener("click", (event) => {
  const button = event.target.closest(".photo-open");
  if (!button) return;
  const photo = photos.find((item) => item.photo_path === button.dataset.photoPath);
  if (photo) showPhoto(photo);
});
elements.dialogClose.addEventListener("click", () => elements.dialog.close());
elements.dialog.addEventListener("click", (event) => {
  if (event.target === elements.dialog) elements.dialog.close();
});

loadAtlas().catch((error) => {
  console.error(error);
  elements.mapCount.textContent = "Atlas unavailable";
  elements.galleryCount.textContent = "Photo list unavailable";
  elements.loadError.hidden = false;
});
