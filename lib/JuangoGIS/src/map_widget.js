/* JuangoGIS's map widget (Django's OLMapWidget.js, on Leaflet): draws and edits points, lines and polygons, and their
   Multi and collection forms, into the widget's textarea. Plain JavaScript on Leaflet's core (no plugins).
   Click the map to add a point or a vertex; a line or polygon ends with a double click, a click on its last (a
   polygon's first) vertex, the Finish button or Enter; Escape drops it. Drag a vertex to move it, drag a midpoint to
   add one, shift-click a vertex to delete it. "Delete all Features" empties the map. */
(function () {
  "use strict";
  if (window.JuangoMapWidget) return;

  var LAYERS = {
    osm: function () {
      return L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png",
                         { maxZoom: 19, attribution: "&copy; OpenStreetMap contributors" });
    },
    nasaWorldview: function () {
      return L.tileLayer("https://gibs.earthdata.nasa.gov/wmts/epsg3857/best/BlueMarble_ShadedRelief_Bathymetry/default/" +
                         "GoogleMapsCompatible_Level8/{z}/{y}/{x}.jpeg", { maxZoom: 8, attribution: "NASA Worldview" });
    }
  };
  var R2D = 180 / Math.PI, EARTH = 6378137;

  // map_srid's coordinates <-> longitude/latitude (Leaflet's): 4326 as they are, 3857 (900913) Web Mercator
  function fromLonLat(srid, c) {
    if (srid !== 3857 && srid !== 900913) return [c[0], c[1]];
    var lat = Math.max(Math.min(c[1], 89.99999), -89.99999);
    return [EARTH * c[0] / R2D, EARTH * Math.log(Math.tan(Math.PI / 4 + lat / R2D / 2))];
  }
  function toLonLat(srid, c) {
    if (srid !== 3857 && srid !== 900913) return [c[0], c[1]];
    return [c[0] / EARTH * R2D, (2 * Math.atan(Math.exp(c[1] / EARTH)) - Math.PI / 2) * R2D];
  }
  function round(x) { return Math.round(x * 1e9) / 1e9; }

  // GeoJSON geometry -> features: {type: "Point" | "LineString" | "Polygon", coords: [[lon, lat], ...]}
  function toFeatures(g, out) {
    out = out || [];
    if (!g) return out;
    var t = g.type, c = g.coordinates;
    if (t === "Point") out.push({ type: "Point", coords: [c.slice(0, 2)] });
    else if (t === "LineString") out.push({ type: "LineString", coords: c.map(function (p) { return p.slice(0, 2); }) });
    else if (t === "Polygon") out.push({ type: "Polygon", coords: c[0].slice(0, c[0].length - 1).map(function (p) { return p.slice(0, 2); }),
                                         holes: c.slice(1) });
    else if (t === "MultiPoint") c.forEach(function (p) { toFeatures({ type: "Point", coordinates: p }, out); });
    else if (t === "MultiLineString") c.forEach(function (l) { toFeatures({ type: "LineString", coordinates: l }, out); });
    else if (t === "MultiPolygon") c.forEach(function (p) { toFeatures({ type: "Polygon", coordinates: p }, out); });
    else if (t === "GeometryCollection") g.geometries.forEach(function (x) { toFeatures(x, out); });
    return out;
  }
  function featureGeometry(f, conv) {
    var cs = f.coords.map(conv);
    if (f.type === "Point") return { type: "Point", coordinates: cs[0] };
    if (f.type === "LineString") return { type: "LineString", coordinates: cs };
    var holes = (f.holes || []).map(function (r) { return r.map(conv); });
    return { type: "Polygon", coordinates: [cs.concat([cs[0]])].concat(holes) };
  }
  function wktCoords(cs) { return cs.map(function (c) { return c[0] + " " + c[1]; }).join(", "); }
  function wkt(g) {
    var t = g.type.toUpperCase(), c = g.coordinates;
    if (g.type === "GeometryCollection") return t + "(" + g.geometries.map(wkt).join(", ") + ")";
    if (g.type === "Point") return t + "(" + c[0] + " " + c[1] + ")";
    if (g.type === "LineString") return t + "(" + wktCoords(c) + ")";
    if (g.type === "Polygon") return t + "(" + c.map(function (r) { return "(" + wktCoords(r) + ")"; }).join(", ") + ")";
    if (g.type === "MultiPoint") return t + "(" + c.map(function (p) { return "(" + p[0] + " " + p[1] + ")"; }).join(", ") + ")";
    if (g.type === "MultiLineString") return t + "(" + c.map(function (l) { return "(" + wktCoords(l) + ")"; }).join(", ") + ")";
    return t + "(" + c.map(function (p) { return "(" + p.map(function (r) { return "(" + wktCoords(r) + ")"; }).join(", ") + ")"; }).join(", ") + ")";
  }

  function MapWidget(wrapper) {
    var ta = wrapper.querySelector("textarea"), optsEl = document.getElementById(ta.id + "_mapwidget_options");
    var opts = { default_lat: 0, default_lon: 0, default_zoom: 12 };
    var given = optsEl ? JSON.parse(optsEl.textContent) : {};
    for (var k in given) if (Object.prototype.hasOwnProperty.call(given, k)) opts[k] = given[k];
    opts.id = ta.id;
    var name = opts.geom_name || "Geometry";
    this.opts = opts;
    this.textarea = ta;
    this.wrapper = wrapper;
    this.srid = +(opts.map_srid || 4326);
    this.format = wrapper.getAttribute("data-format") || "geojson";
    this.isCollection = name.indexOf("Multi") >= 0 || name.indexOf("Collection") >= 0;
    this.collectionName = name;
    this.editable = wrapper.getAttribute("data-editable") !== "false" && !ta.disabled;
    var base = name.replace(/^Multi/, "");
    this.types = base === "Geometry" || base === "GeometryCollection" ? ["Point", "LineString", "Polygon"] : [base];
    this.drawType = this.types[0];
    this.features = [];
    this.sketch = null;
    var initial = wrapper.getAttribute("data-initial");
    if (initial) { try { this.features = toFeatures(JSON.parse(initial)); } catch (e) { this.features = []; } }

    var el = wrapper.querySelector(".geo-map");
    this.map = L.map(el, { doubleClickZoom: false });
    var bl = opts.base_layer;
    (typeof bl === "string" && LAYERS[bl] ? LAYERS[bl]() :
     typeof bl === "string" && bl.indexOf("{z}") >= 0 ? L.tileLayer(bl, { maxZoom: 19 }) : LAYERS.osm()).addTo(this.map);
    this.layer = L.layerGroup().addTo(this.map);
    this.handles = L.layerGroup().addTo(this.map);
    this.sketchLayer = L.layerGroup().addTo(this.map);

    var self = this;
    if (this.editable) {
      this.toolbar = L.DomUtil.create("div", "geo-toolbar", el);
      this.toolbar.style.cssText = "position:absolute;top:8px;right:8px;z-index:1000;display:flex;gap:4px";
      L.DomEvent.disableClickPropagation(this.toolbar);
      this.typeButtons = {};
      if (this.types.length > 1) this.types.forEach(function (t) {
        var b = self.button(t === "LineString" ? "Line" : t, function () { self.setDrawType(t); });
        b.className += " geo-type-" + t;
        self.typeButtons[t] = b;
      });
      this.finishButton = this.button("Finish", function () { self.finish(); });
      this.map.on("click", function (e) { self.click(e.latlng); });
      this.map.on("dblclick", function () { self.finish(); });
      L.DomEvent.on(el, "keydown", function (e) {
        if (e.key === "Enter") { e.preventDefault(); self.finish(); }
        else if (e.key === "Escape") self.cancel();
      });
      var clear = wrapper.querySelector(".clear_features a");
      if (clear) clear.addEventListener("click", function (e) { e.preventDefault(); self.clearFeatures(); });
    }
    this.redraw();
    var b = this.layer.getLayers().length ? L.featureGroup(this.layer.getLayers()).getBounds() : null;
    if (b && b.isValid()) this.map.fitBounds(b, { maxZoom: 16 });
    else this.map.setView([opts.default_lat, opts.default_lon], opts.default_zoom);
    this.updateToolbar();
    MapWidget.widgets[ta.id] = this;
  }

  MapWidget.prototype.button = function (label, fn) {
    var b = L.DomUtil.create("a", "geo-button", this.toolbar);
    b.href = "#";
    b.textContent = label;
    b.style.cssText = "background:#fff;color:#333;border:2px solid rgba(0,0,0,.25);border-radius:4px;padding:2px 6px;" +
                      "font:12px sans-serif;text-decoration:none;cursor:pointer";
    L.DomEvent.on(b, "click", function (e) { L.DomEvent.preventDefault(e); fn(); });
    return b;
  };
  MapWidget.prototype.canDraw = function () { return this.editable && (this.isCollection || this.features.length === 0); };
  MapWidget.prototype.updateToolbar = function () {
    if (!this.toolbar) return;
    var draw = this.canDraw(), self = this;
    Object.keys(this.typeButtons).forEach(function (t) {
      var b = self.typeButtons[t];
      b.style.display = draw ? "" : "none";
      b.style.background = t === self.drawType ? "#ddd" : "#fff";
    });
    this.finishButton.style.display = this.sketch && this.sketch.coords.length ? "" : "none";
    this.map.getContainer().style.cursor = draw ? "crosshair" : "";
  };
  MapWidget.prototype.setDrawType = function (t) {
    this.cancel();
    this.drawType = t;
    this.updateToolbar();
  };

  // drawing
  MapWidget.prototype.click = function (latlng) {
    if (!this.canDraw()) return;
    var c = [round(latlng.lng), round(latlng.lat)];
    if (this.drawType === "Point") {
      this.features.push({ type: "Point", coords: [c] });
      this.changed();
      return;
    }
    if (!this.sketch) this.sketch = { type: this.drawType, coords: [] };
    this.sketch.coords.push(c);
    this.drawSketch();
  };
  MapWidget.prototype.minPoints = function (t) { return t === "Polygon" ? 3 : 2; };
  MapWidget.prototype.finish = function () {
    var s = this.sketch;
    if (!s) return;
    // (a double click adds its point twice)
    var cs = s.coords.filter(function (c, i) { return i === 0 || c[0] !== s.coords[i - 1][0] || c[1] !== s.coords[i - 1][1]; });
    if (cs.length < this.minPoints(s.type)) return;
    this.sketch = null;
    this.sketchLayer.clearLayers();
    this.features.push({ type: s.type, coords: cs });
    this.changed();
  };
  MapWidget.prototype.cancel = function () {
    this.sketch = null;
    this.sketchLayer.clearLayers();
    this.updateToolbar();
  };
  MapWidget.prototype.drawSketch = function () {
    var self = this, s = this.sketch;
    this.sketchLayer.clearLayers();
    var lls = s.coords.map(function (c) { return [c[1], c[0]]; });
    // (a line needs two points: Leaflet can't draw one of a single point)
    if (lls.length > 1)
      (s.type === "Polygon" && lls.length > 2 ? L.polygon(lls, { dashArray: "4 4" }) : L.polyline(lls, { dashArray: "4 4" })).addTo(this.sketchLayer);
    lls.forEach(function (ll, i) {
      var closing = (s.type === "Polygon" && i === 0) || (s.type === "LineString" && i === lls.length - 1);
      var m = L.circleMarker(ll, { radius: 5, weight: 2, fillOpacity: 1, fillColor: closing ? "#ffcc00" : "#fff",
                                   bubblingMouseEvents: false }).addTo(self.sketchLayer);
      if (closing) m.on("click", function () { self.finish(); });
    });
    this.updateToolbar();
  };

  // the features, with a handle on each vertex and between vertices
  MapWidget.prototype.redraw = function () {
    var self = this;
    this.layer.clearLayers();
    this.handles.clearLayers();
    this.features.forEach(function (f, fi) {
      var lls = f.coords.map(function (c) { return [c[1], c[0]]; });
      if (f.type === "Point") {
        if (!self.editable) L.circleMarker(lls[0], { radius: 6 }).addTo(self.layer);
        else self.vertex(f, fi, 0, lls[0], true);
        return;
      }
      var holes = (f.holes || []).map(function (r) { return r.map(function (c) { return [c[1], c[0]]; }); });
      (f.type === "Polygon" ? L.polygon([lls].concat(holes)) : L.polyline(lls)).addTo(self.layer);
      if (!self.editable) return;
      lls.forEach(function (ll, i) { self.vertex(f, fi, i, ll, false); });
      var n = lls.length, last = f.type === "Polygon" ? n : n - 1;
      for (var i = 0; i < last; i++) self.midpoint(f, i, lls[i], lls[(i + 1) % n]);
    });
    this.updateToolbar();
  };
  MapWidget.prototype.vertex = function (f, fi, i, ll, isPoint) {
    var self = this;
    var icon = L.divIcon({ className: "geo-vertex", iconSize: isPoint ? [14, 14] : [10, 10],
                           html: "<div style='width:100%;height:100%;box-sizing:border-box;border:2px solid #3388ff;background:#fff;border-radius:" +
                                 (isPoint ? "50%" : "2px") + "'></div>" });
    var m = L.marker(ll, { icon: icon, draggable: true }).addTo(this.handles);
    m.on("dragend", function () {
      var p = m.getLatLng();
      f.coords[i] = [round(p.lng), round(p.lat)];
      self.changed();
    });
    m.on("click", function (e) {
      if (!(e.originalEvent && e.originalEvent.shiftKey)) return;
      self.deleteVertex(fi, i);
    });
  };
  MapWidget.prototype.midpoint = function (f, i, a, b) {
    var self = this;
    var icon = L.divIcon({ className: "geo-midpoint", iconSize: [8, 8],
                           html: "<div style='width:100%;height:100%;border:1px solid #3388ff;background:#fff;opacity:.7;border-radius:50%'></div>" });
    var m = L.marker([(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], { icon: icon, draggable: true }).addTo(this.handles);
    m.on("dragend", function () {
      var p = m.getLatLng();
      f.coords.splice(i + 1, 0, [round(p.lng), round(p.lat)]);
      self.changed();
    });
  };
  MapWidget.prototype.deleteVertex = function (fi, i) {
    var f = this.features[fi];
    f.coords.splice(i, 1);
    if (f.coords.length < (f.type === "Point" ? 1 : this.minPoints(f.type))) this.features.splice(fi, 1);
    this.changed();
  };
  MapWidget.prototype.clearFeatures = function () {
    this.features = [];
    this.cancel();
    this.redraw();
    this.textarea.value = "";
  };
  MapWidget.prototype.changed = function () {
    this.redraw();
    this.serialize();
  };

  // the textarea: GeoJSON, WKT or EWKT in map_srid (Django's serializeFeatures)
  MapWidget.prototype.geometry = function () {
    var srid = this.srid, conv = function (c) { return fromLonLat(srid, c).map(round); };
    var fs = this.features;
    if (!fs.length) return null;
    if (!this.isCollection) return featureGeometry(fs[0], conv);
    var gs = fs.map(function (f) { return featureGeometry(f, conv); });
    var name = this.collectionName;
    if (name === "MultiPoint") return { type: "MultiPoint", coordinates: gs.map(function (g) { return g.coordinates; }) };
    if (name === "MultiLineString") return { type: "MultiLineString", coordinates: gs.map(function (g) { return g.coordinates; }) };
    if (name === "MultiPolygon") return { type: "MultiPolygon", coordinates: gs.map(function (g) { return g.coordinates; }) };
    return { type: "GeometryCollection", geometries: gs };
  };
  MapWidget.prototype.serialize = function () {
    var g = this.geometry();
    this.textarea.value = !g ? "" : this.format === "geojson" ? JSON.stringify(g) :
      (this.format === "ewkt" ? "SRID=" + this.srid + ";" : "") + wkt(g);
    this.textarea.dispatchEvent(new Event("change", { bubbles: true }));
  };

  MapWidget.widgets = {};
  MapWidget.toLonLat = toLonLat;
  MapWidget.fromLonLat = fromLonLat;
  MapWidget.init = function (wrapper) {
    if (!window.L || wrapper.getAttribute("data-initialized") || wrapper.id.indexOf("__prefix__") >= 0) return null;
    wrapper.setAttribute("data-initialized", "1");
    return new MapWidget(wrapper);
  };
  MapWidget.initIn = function (section) {
    section.querySelectorAll(".geo-map-wrapper").forEach(MapWidget.init);
  };
  // (an inline formset's new row: its widget's script doesn't run when the row is copied, as Django's formset:added)
  document.addEventListener("formset:added", function (e) { MapWidget.initIn(e.target); });
  window.JuangoMapWidget = MapWidget;
})();
