import { LightningElement, api } from 'lwc';
import { loadScript, loadStyle } from 'lightning/platformResourceLoader';
import LEAFLET from '@salesforce/resourceUrl/leaflet';

const GREEN = '#2e844a';
const RED = '#ba0517';
// Check-in -> check-out (the visit's trip).
const LINE_TRIP = '#2e844a';
// Check-out -> next check-in.
const LINE_TRAVEL = '#706e6b';
// Check-in -> customer's billing address (where the salesperson was heading).
const LINE_TO_ADDRESS = '#0176d3';
// Check-out -> customer's billing address (how far from the customer the visit ended).
const LINE_FROM_ADDRESS = '#dd7a01';
/** A check-out within this distance of the billing address counts as "At customer". */
export const AT_CUSTOMER_METERS = 300;
/**
 * Rough size of the area Salesforce's geocode stands for when the lead address is
 * not precise (Lead.GeocodeAccuracy). Drawn as a shaded circle instead of a pin.
 */
const APPROX_RADIUS_M = { pin: 3000, area: 2000, city: 8000, state: 120000 };
const APPROX_COLOR = '#0176d3';
// Customer billing-address markers: Pending (planned, not visited yet), Completed, or visited without a plan.
const ADDRESS_PENDING = '#dd7a01';
const ADDRESS_COMPLETED = '#2e844a';
const ADDRESS_OTHER = '#706e6b';
const MARKER_SIZE = 26;
// Markers at exactly the same spot are fanned out on a ring of this many pixels.
const OVERLAP_RADIUS_PX = 18;
// Never zoom in past town level, so town names and main roads stay visible around the visits.
const MAX_FIT_ZOOM = 14;
// Markers closer than this (metres) are fanned out, so a check-in and check-out at the same shop are both visible.
const NEAR_METERS = 200;
// Markers closer than this on screen (pixels) at the current zoom are fanned out too, so none hides another.
const OVERLAP_PX = 24;
const LABEL_PANE = 'fsLineLabels';
// Room kept around the points so markers, fanned-out markers and line labels are never cut off.
const FIT_PADDING_PX = 60;
// Popups opened near the edge pan the map until they are fully visible.
const POPUP_PAN_PADDING_PX = 40;

/**
 * Shared Leaflet + OpenStreetMap map for field sales visits (Expense Management
 * day map and Check In detail page).
 *
 * `stops` are visits in order (shape of FieldSalesDailyTravelController.Stop).
 * Each visit gets a numbered check-in marker (green circle) and check-out marker
 * (red square). Lines show distance only: a solid green line joins a visit's check-in
 * and check-out, a dashed grey line leads to the next visit, and when the visit's
 * customer address is known (`locations`, matched on `stop.customerId`), a blue dotted
 * line runs from the check-in to the address and an orange dotted line from the
 * check-out to the address. The map fits itself to the points and re-fits when its size changes.
 *
 * `locations` are customers' billing addresses (shape of
 * FieldSalesDailyTravelController.Location); each gets a house marker coloured by
 * its Day Plan status, so the map shows the customers even before any visit.
 * Optional `location.objectApiName` ('Lead' when blank, or 'Account') sets the popup
 * heading and the record it links to.
 *
 * Fires `markerclick` (detail: { stopId, kind }) when a visit marker is clicked.
 */
export default class FieldSalesLeafletMap extends LightningElement {
    /** Map height (CSS length). */
    @api height = '22rem';
    /** Visit whose check-in popup opens after the next draw. */
    @api popupStopId;

    mapError;
    leaflet;
    map;
    markerLayer;
    mapHost;
    resizeObserver;
    markersByStop = new Map();
    /** Every marker drawn ({ marker, point, offset }), re-spread whenever the zoom changes. */
    drawnMarkers = [];
    fittedPoints = [];
    drawnVersion = -1;
    version = 0;
    _stops = [];
    _locations = [];

    @api
    get stops() {
        return this._stops;
    }
    set stops(value) {
        this._stops = value || [];
        this.version++;
    }

    @api
    get locations() {
        return this._locations;
    }
    set locations(value) {
        this._locations = value || [];
        this.version++;
    }

    connectedCallback() {
        this.loadLeaflet();
    }

    disconnectedCallback() {
        if (this.resizeObserver) {
            this.resizeObserver.disconnect();
            this.resizeObserver = undefined;
        }
        if (this.map) {
            this.map.remove();
            this.map = undefined;
        }
    }

    renderedCallback() {
        this.drawMap();
    }

    async loadLeaflet() {
        try {
            await Promise.all([loadStyle(this, `${LEAFLET}/leaflet.css`), loadScript(this, `${LEAFLET}/leaflet.js`)]);
            this.leaflet = window.L;
            this.version++;
            this.drawMap();
        } catch (error) {
            this.mapError = 'The map could not be loaded. Please refresh the page.';
        }
    }

    // ------------------------------------------------------------ Public API

    /** Enlarge (or restore) a visit's markers; zooms out if they are off-screen. */
    @api
    emphasize(stopId, on) {
        const entries = this.markersByStop.get(stopId) || [];
        entries.forEach(({ marker, point, offset }) => {
            marker.setIcon(markerIcon(this.leaflet, point, offset, on));
            marker.setZIndexOffset(on ? 1000 : 0);
        });
        if (on) {
            this.ensureVisible(entries.map((entry) => entry.point));
        }
    }

    /** Open the popup of a visit's check-in ('in') or check-out ('out') marker. */
    @api
    openPopup(stopId, kind = 'in') {
        const entries = this.markersByStop.get(stopId) || [];
        const entry = entries.find((e) => e.point.kind === kind) || entries[0];
        if (entry) {
            this.ensureVisible([entry.point]);
            entry.marker.openPopup();
        }
    }

    // ------------------------------------------------------------ View state

    get points() {
        const points = [];
        this._stops.forEach((stop) => {
            if (stop.checkInLatitude != null && stop.checkInLongitude != null) {
                points.push({
                    kind: 'in',
                    stop,
                    lat: Number(stop.checkInLatitude),
                    lng: Number(stop.checkInLongitude),
                    time: stop.checkInTime,
                    place: place(stop.checkInAddress, stop.checkInLatitude, stop.checkInLongitude)
                });
            }
            if (stop.checkOutLatitude != null && stop.checkOutLongitude != null) {
                points.push({
                    kind: 'out',
                    stop,
                    lat: Number(stop.checkOutLatitude),
                    lng: Number(stop.checkOutLongitude),
                    time: stop.checkOutTime,
                    place: place(stop.checkOutAddress, stop.checkOutLatitude, stop.checkOutLongitude)
                });
            }
        });
        return points;
    }

    /** Customer billing addresses that have coordinates. */
    get addressPoints() {
        return this._locations
            .filter((location) => location.latitude != null && location.longitude != null)
            .map((location) => ({
                kind: 'address',
                location,
                lat: Number(location.latitude),
                lng: Number(location.longitude)
            }));
    }

    get hasMarkers() {
        return this.points.length > 0 || this.addressPoints.length > 0;
    }

    get hasVisitMarkers() {
        return this.points.length > 0;
    }

    get hasAddressMarkers() {
        return this.addressPoints.length > 0;
    }

    get hasApproximateAddress() {
        return this.addressPoints.some((point) => isApproximate(point.location));
    }

    /** The dashed "travel to next" line only exists when more than one visit is shown. */
    get showTravelLegend() {
        return this._stops.length > 1;
    }

    get mapHostClass() {
        return this.hasMarkers ? 'map-host' : 'map-host map-host_hidden';
    }

    get mapHostStyle() {
        return `height:${this.height}`;
    }

    // ------------------------------------------------------------ Drawing

    drawMap() {
        const L = this.leaflet;
        const host = this.template.querySelector('.map-host');
        if (!L || !host) {
            return;
        }
        if (!this.map || this.mapHost !== host) {
            this.createMap(L, host);
        }
        if (this.drawnVersion === this.version) {
            return;
        }
        this.drawnVersion = this.version;

        this.markerLayer.clearLayers();
        this.markersByStop = new Map();
        this.drawnMarkers = [];
        const visitPoints = this.points;
        const addressPoints = this.addressPoints;
        // Addresses first, so visit markers are drawn on top of them.
        const points = [...addressPoints, ...visitPoints];
        if (!points.length) {
            this.fittedPoints = [];
            return;
        }
        this.map.invalidateSize();

        this.drawLines(L, visitPoints);
        // Hidden for now: dotted "Check-in → address" (blue) and "Check-out → address" (orange) lines.
        // this.drawAddressLines(L, visitPoints);
        // An open visit (checked in, not yet checked out) shows how far the check-in is from the lead's
        // address; once checked out, only the check-in → check-out line is drawn.
        this.drawOpenVisitLeadLines(L, visitPoints);
        const offsets = overlapOffsets(points);
        points.forEach((point, index) => {
            const offset = offsets[index];
            if (point.kind === 'address') {
                // Hidden for now: the approximate-area circle around a city / state level lead location.
                // if (isApproximate(point.location)) {
                //     L.circle([point.lat, point.lng], {
                //         radius: APPROX_RADIUS_M[point.location.level],
                //         color: APPROX_COLOR,
                //         weight: 1.5,
                //         opacity: 0.8,
                //         dashArray: '4 6',
                //         fillColor: APPROX_COLOR,
                //         fillOpacity: 0.08,
                //         interactive: false
                //     }).addTo(this.markerLayer);
                // }
                const addressMarker = L.marker([point.lat, point.lng], {
                    icon: addressIcon(L, point, offset),
                    title: `${point.location.accountName} (${objectName(point.location)} address)`,
                    riseOnHover: true
                })
                    .bindPopup(addressPopupHtml(point.location), {
                        maxWidth: 280,
                        autoPan: true,
                        autoPanPadding: [POPUP_PAN_PADDING_PX, POPUP_PAN_PADDING_PX]
                    })
                    .addTo(this.markerLayer);
                this.drawnMarkers.push({ marker: addressMarker, point, offset });
                return;
            }
            const marker = L.marker([point.lat, point.lng], {
                icon: markerIcon(L, point, offset, false),
                title: `${point.stop.sequence}. ${point.kind === 'in' ? 'Check-in' : 'Check-out'} ${formatTime(point.time)}`,
                riseOnHover: true
            })
                .bindPopup(popupHtml(point), {
                    maxWidth: 280,
                    autoPan: true,
                    autoPanPadding: [POPUP_PAN_PADDING_PX, POPUP_PAN_PADDING_PX]
                })
                .on('click', () => {
                    this.dispatchEvent(new CustomEvent('markerclick', { detail: { stopId: point.stop.checkInId, kind: point.kind } }));
                })
                .addTo(this.markerLayer);

            const entry = { marker, point, offset };
            this.drawnMarkers.push(entry);
            const id = point.stop.checkInId;
            if (!this.markersByStop.has(id)) {
                this.markersByStop.set(id, []);
            }
            this.markersByStop.get(id).push(entry);
        });

        // The approximate-area circle is hidden, so the map fits the markers only.
        // const fitPoints = [...points, ...addressPoints.filter((point) => isApproximate(point.location)).flatMap(circleCorners)];
        const fitPoints = points;
        this.fittedPoints = fitPoints;
        this.fitTo(L, fitPoints);
        // The card may still be laying out on first render; re-measure and fit once it has settled.
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        requestAnimationFrame(() => {
            if (this.map && this.fittedPoints === fitPoints) {
                this.map.invalidateSize();
                this.fitTo(L, fitPoints);
                this.spreadOverlaps();
                if (this.popupStopId && this.markersByStop.has(this.popupStopId)) {
                    this.markersByStop.get(this.popupStopId)[0].marker.openPopup();
                }
            }
        });
    }

    createMap(L, host) {
        if (this.map) {
            this.map.remove();
        }
        this.map = L.map(host, { scrollWheelZoom: false, tap: true });
        L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
            maxZoom: 19,
            attribution: '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank">OpenStreetMap</a> contributors'
        }).addTo(this.map);
        this.map.createPane(LABEL_PANE);
        this.map.getPane(LABEL_PANE).style.zIndex = 550;
        this.map.getPane(LABEL_PANE).style.pointerEvents = 'none';
        this.markerLayer = L.layerGroup().addTo(this.map);
        // Markers far apart when zoomed in can sit on top of each other when zoomed out.
        this.map.on('zoomend', () => this.spreadOverlaps());
        this.mapHost = host;
        this.drawnVersion = -1;
        this.watchSize(host);
    }

    /** Re-fit whenever the map area changes size (page layout settling, panel resize, phone rotation). */
    watchSize(host) {
        if (this.resizeObserver) {
            this.resizeObserver.disconnect();
        }
        if (typeof ResizeObserver === 'undefined') {
            return;
        }
        let lastWidth = 0;
        let lastHeight = 0;
        this.resizeObserver = new ResizeObserver(() => {
            const { offsetWidth, offsetHeight } = host;
            if (!offsetWidth || !offsetHeight || (offsetWidth === lastWidth && offsetHeight === lastHeight)) {
                return;
            }
            lastWidth = offsetWidth;
            lastHeight = offsetHeight;
            if (this.map) {
                this.map.invalidateSize();
                if (this.fittedPoints.length) {
                    this.fitTo(this.leaflet, this.fittedPoints);
                }
            }
        });
        this.resizeObserver.observe(host);
    }

    /**
     * Solid green line: check-in to check-out of a visit, labelled with its distance.
     * Dashed grey line: check-out to the next check-in, labelled with the straight-line distance.
     * Distance only, never cost.
     */
    drawLines(L, points) {
        for (let i = 1; i < points.length; i++) {
            const from = points[i - 1];
            const to = points[i];
            const sameVisit = from.stop.checkInId === to.stop.checkInId;
            if (sameVisit) {
                this.addLine(L, from, to, { color: LINE_TRIP, weight: 3, opacity: 0.9 }, formatKm(from.stop.distanceKm));
            }
            // Hidden for now: the dashed grey "to next visit" line between visits.
            // else {
            //     this.addLine(
            //         L,
            //         from,
            //         to,
            //         { color: LINE_TRAVEL, weight: 3, opacity: 0.85, dashArray: '6 8' },
            //         formatDistance(distanceMeters(from, to))
            //     );
            // }
        }
    }

    /**
     * Dotted lines to each visit's customer billing address: blue from the check-in
     * ("to address"), orange from the check-out ("from address"). Display only.
     */
    /**
     * Dotted blue line from the check-in to the lead's address (house marker), labelled
     * with the straight-line distance, only while the visit is not checked out.
     */
    drawOpenVisitLeadLines(L, points) {
        const addresses = new Map();
        this.addressPoints.forEach((point) => addresses.set(point.location.accountId, point));
        points.forEach((point) => {
            if (point.kind !== 'in' || point.stop.checkOutTime) {
                return;
            }
            const address = addresses.get(point.stop.customerId);
            if (!address) {
                return;
            }
            const approximate = isApproximate(address.location) ? ' (approx.)' : '';
            this.addLine(
                L,
                point,
                address,
                { color: LINE_TO_ADDRESS, weight: 2.5, opacity: 0.85, dashArray: '2 7', lineCap: 'round' },
                `${formatDistance(distanceMeters(point, address))} to lead${approximate}`
            );
        });
    }

    drawAddressLines(L, points) {
        const addresses = new Map();
        this.addressPoints.forEach((point) => addresses.set(point.location.accountId, point));
        points.forEach((point) => {
            const address = addresses.get(point.stop.customerId);
            // A distance to the middle of a city or state would be misleading.
            if (!address || isApproximate(address.location)) {
                return;
            }
            const meters = distanceMeters(point, address);
            if (point.kind === 'in') {
                this.addLine(
                    L,
                    point,
                    address,
                    { color: LINE_TO_ADDRESS, weight: 2.5, opacity: 0.85, dashArray: '2 7', lineCap: 'round' },
                    `to address ${formatDistance(meters)}`
                );
            } else {
                this.addLine(
                    L,
                    point,
                    address,
                    { color: LINE_FROM_ADDRESS, weight: 2.5, opacity: 0.9, dashArray: '2 7', lineCap: 'round' },
                    `${formatDistance(meters)} from address`
                );
            }
        });
    }

    addLine(L, from, to, style, label) {
        const line = L.polyline(
            [
                [from.lat, from.lng],
                [to.lat, to.lng]
            ],
            style
        ).addTo(this.markerLayer);
        if (label) {
            line.bindTooltip(lineLabelHtml(label, style.color), {
                permanent: true,
                direction: 'center',
                opacity: 0.95,
                // Below the markers, so a label can never hide a check-in or check-out marker.
                pane: LABEL_PANE
            });
        }
        const weight = style.weight;
        line.on('mouseover', () => line.setStyle({ weight: weight + 3 }));
        line.on('mouseout', () => line.setStyle({ weight }));
    }

    /**
     * Fans out markers that overlap on screen at the current zoom (e.g. two shops in
     * the same town when the whole country is shown), so every marker stays visible.
     * Markers already apart keep their exact spot.
     */
    spreadOverlaps() {
        if (!this.map || !this.leaflet || !this.drawnMarkers.length) {
            return;
        }
        const pixels = this.drawnMarkers.map((entry) => this.map.latLngToLayerPoint([entry.point.lat, entry.point.lng]));
        const groups = [];
        pixels.forEach((pixel, index) => {
            const group = groups.find((g) => pixels[g[0]].distanceTo(pixel) < OVERLAP_PX);
            if (group) {
                group.push(index);
            } else {
                groups.push([index]);
            }
        });
        const offsets = this.drawnMarkers.map(() => [0, 0]);
        groups.forEach((indexes) => {
            if (indexes.length < 2) {
                return;
            }
            // Bigger ring for bigger groups, so the markers do not touch.
            const radius = Math.max(OVERLAP_RADIUS_PX, Math.round((MARKER_SIZE * indexes.length) / (2 * Math.PI)) + 4);
            indexes.forEach((markerIndex, i) => {
                const angle = (2 * Math.PI * i) / indexes.length - Math.PI / 2;
                offsets[markerIndex] = [Math.round(radius * Math.cos(angle)), Math.round(radius * Math.sin(angle))];
            });
        });
        this.drawnMarkers.forEach((entry, index) => {
            const offset = offsets[index];
            if (entry.offset[0] === offset[0] && entry.offset[1] === offset[1]) {
                return;
            }
            entry.offset = offset;
            entry.marker.setIcon(
                entry.point.kind === 'address' ? addressIcon(this.leaflet, entry.point, offset) : markerIcon(this.leaflet, entry.point, offset, false)
            );
        });
    }

    /** Zoom out (never in) so the given points are inside the visible map area. */
    ensureVisible(points) {
        if (!this.map || !points.length) {
            return;
        }
        const inner = this.map.getBounds().pad(-0.08);
        const outside = points.some((p) => !inner.contains([p.lat, p.lng]));
        if (outside) {
            this.fitTo(this.leaflet, [...this.fittedPoints, ...points]);
        }
    }

    /**
     * Show every point with room to spare, but never closer than town level, so the
     * town names and main roads around the visits are always on screen.
     */
    fitTo(L, points) {
        if (!this.map || !points.length) {
            return;
        }
        const unique = new Set(points.map((p) => `${p.lat},${p.lng}`));
        if (unique.size === 1) {
            this.map.setView([points[0].lat, points[0].lng], MAX_FIT_ZOOM, { animate: false });
            return;
        }
        this.map.fitBounds(L.latLngBounds(points.map((p) => [p.lat, p.lng])), {
            padding: [FIT_PADDING_PX, FIT_PADDING_PX],
            maxZoom: MAX_FIT_ZOOM,
            animate: true
        });
    }
}

// ---------------------------------------------------------------- Helpers

/**
 * Pixel offsets so markers within NEAR_METERS of each other (e.g. the check-in and
 * check-out at one shop) are fanned out on a small ring and all stay visible at town zoom.
 */
function overlapOffsets(points) {
    const groups = [];
    points.forEach((point, index) => {
        const group = groups.find((g) => distanceMeters(points[g[0]], point) < NEAR_METERS);
        if (group) {
            group.push(index);
        } else {
            groups.push([index]);
        }
    });
    const offsets = points.map(() => [0, 0]);
    groups.forEach((indexes) => {
        if (indexes.length < 2) {
            return;
        }
        indexes.forEach((pointIndex, i) => {
            const angle = (2 * Math.PI * i) / indexes.length - Math.PI / 2;
            offsets[pointIndex] = [Math.round(OVERLAP_RADIUS_PX * Math.cos(angle)), Math.round(OVERLAP_RADIUS_PX * Math.sin(angle))];
        });
    });
    return offsets;
}

/** Green numbered circle for check-in, red numbered square for check-out; larger when emphasized. */
function markerIcon(L, point, offset, emphasized) {
    const isIn = point.kind === 'in';
    const size = emphasized ? MARKER_SIZE + 10 : MARKER_SIZE;
    const style = [
        `width:${size}px`,
        `height:${size}px`,
        `background:${isIn ? GREEN : RED}`,
        `border-radius:${isIn ? '50%' : '5px'}`,
        `border:${emphasized ? 3 : 2}px solid #fff`,
        `box-shadow:0 ${emphasized ? 3 : 1}px ${emphasized ? 10 : 4}px rgba(0,0,0,.5)`,
        'color:#fff',
        `font:700 ${emphasized ? 14 : 12}px/${size - (emphasized ? 6 : 4)}px Arial,sans-serif`,
        'text-align:center'
    ].join(';');
    const half = size / 2;
    return L.divIcon({
        className: '',
        html: `<div style="${style}">${point.stop.sequence}</div>`,
        iconSize: [size, size],
        // Shifting the anchor moves the icon by +offset on screen.
        iconAnchor: [half - offset[0], half - offset[1]],
        popupAnchor: [offset[0], offset[1] - half]
    });
}

/** House marker at a customer's billing address, coloured by Day Plan status. */
function addressIcon(L, point, offset) {
    const size = MARKER_SIZE;
    const color = addressColor(point.location.planStatus);
    const style = [
        `width:${size}px`,
        `height:${size}px`,
        'background:#fff',
        `border:2px solid ${color}`,
        'border-radius:6px',
        'box-shadow:0 1px 4px rgba(0,0,0,.45)',
        'display:flex',
        'align-items:center',
        'justify-content:center'
    ].join(';');
    const house =
        '<svg width="16" height="16" viewBox="0 0 24 24" aria-hidden="true">' +
        `<path fill="${color}" d="M12 3 2 11.5h3V21h5.5v-6h3v6H19v-9.5h3z"/></svg>`;
    const label = [
        'position:absolute',
        `top:${size + 2}px`,
        'left:50%',
        'transform:translateX(-50%)',
        'max-width:140px',
        'overflow:hidden',
        'text-overflow:ellipsis',
        'white-space:nowrap',
        'padding:0 4px',
        'border-radius:3px',
        'background:rgba(255,255,255,.92)',
        'box-shadow:0 1px 2px rgba(0,0,0,.25)',
        `color:${color}`,
        'font:600 11px/16px Arial,sans-serif'
    ].join(';');
    const half = size / 2;
    return L.divIcon({
        className: '',
        html: `<div style="position:relative"><div style="${style}">${house}</div><div style="${label}">${escapeHtml(
            isApproximate(point.location) ? `${point.location.accountName} · ${point.location.level} level` : point.location.accountName
        )}</div></div>`,
        iconSize: [size, size],
        iconAnchor: [half - offset[0], half - offset[1]],
        popupAnchor: [offset[0], offset[1] - half]
    });
}

function addressColor(planStatus) {
    if (planStatus === 'Completed') {
        return ADDRESS_COMPLETED;
    }
    return planStatus === 'Pending' ? ADDRESS_PENDING : ADDRESS_OTHER;
}

/** 'Lead' (default) or 'Account': whose address a house marker shows. */
function objectName(location) {
    return location.objectApiName === 'Account' ? 'Account' : 'Lead';
}

/** Lead / Account, its address and a link to the record. */
function addressPopupHtml(location) {
    const color = addressColor(location.planStatus);
    const object = objectName(location);
    return (
        '<div style="font-size:13px;line-height:1.45;min-width:200px">' +
        `<div style="font-weight:700;color:${color};margin-bottom:2px">${object} address${
            isApproximate(location) ? ` · approximate (${escapeHtml(location.level)} level)` : ''
        }</div>` +
        `<div style="font-weight:700;font-size:14px;margin-bottom:4px">${escapeHtml(location.accountName)}</div>` +
        (location.address ? `<div>${escapeHtml(location.address)}</div>` : '') +
        `<div style="margin-top:6px"><a href="/lightning/r/${object}/${encodeURIComponent(location.accountId)}/view">Open ${object.toLowerCase()} ↗</a></div>` +
        '</div>'
    );
}

/** Full visit details: customer, times and time spent, travel, note, place and a link to the visit. */
function popupHtml(point) {
    const stop = point.stop;
    const isIn = point.kind === 'in';
    const color = isIn ? GREEN : RED;
    const row = (label, value) =>
        value ? `<div><span style="color:#747474">${label}</span> ${escapeHtml(value)}</div>` : '';

    const outText = stop.checkOutTime ? formatTime(stop.checkOutTime) : 'not checked out';
    // Time on the map is hidden for now.
    // const spent = durationLabel(stop.checkInTime, stop.checkOutTime);
    // const times = `${formatTime(stop.checkInTime)} → ${outText}${spent ? ` (${spent})` : ''}`;
    const times = `${formatTime(stop.checkInTime)} → ${outText}`;
    const travel = stop.checkOutTime ? formatKm(stop.distanceKm) : '';

    return (
        `<div style="font-size:13px;line-height:1.45;min-width:200px">` +
        `<div style="font-weight:700;color:${color};margin-bottom:2px">${stop.sequence}. ${isIn ? 'Check-in' : 'Check-out'} · ${escapeHtml(
            formatTime(point.time)
        )}</div>` +
        `<div style="font-weight:700;font-size:14px;margin-bottom:4px">${escapeHtml(stop.customerName)}</div>` +
        row('Visit:', times) +
        row('Distance:', travel) +
        row('Place:', point.place) +
        row('Note:', stop.travelNote) +
        `<div style="margin-top:6px"><a href="/lightning/r/Check_In__c/${encodeURIComponent(stop.checkInId)}/view">Open visit ${escapeHtml(
            stop.checkInName || ''
        )} ↗</a></div>` +
        `</div>`
    );
}

function distanceMeters(a, b) {
    const toRad = (deg) => (deg * Math.PI) / 180;
    const dLat = toRad(b.lat - a.lat);
    const dLng = toRad(b.lng - a.lng);
    const h = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(a.lat)) * Math.cos(toRad(b.lat)) * Math.sin(dLng / 2) ** 2;
    return 2 * 6371000 * Math.atan2(Math.sqrt(Math.min(1, h)), Math.sqrt(Math.max(0, 1 - h)));
}

function lineLabelHtml(text, color) {
    return `<span style="font:600 11px Arial,sans-serif;color:${color}">${escapeHtml(text)}</span>`;
}

// Time on the map is hidden for now.
// function durationLabel(start, end) {
//     if (!start || !end) {
//         return '';
//     }
//     const minutes = Math.max(0, Math.round((new Date(end) - new Date(start)) / 60000));
//     if (minutes < 60) {
//         return `${minutes} min`;
//     }
//     const hours = Math.floor(minutes / 60);
//     const rest = minutes % 60;
//     return rest ? `${hours} h ${rest} min` : `${hours} h`;
// }

function formatKm(value) {
    return `${Number(value || 0).toFixed(2)} km`;
}

/** Metres below 1 km, otherwise km with 2 decimals. */
export function formatDistance(meters) {
    const value = Number(meters || 0);
    return value < 1000 ? `${Math.round(value)} m` : `${(value / 1000).toFixed(2)} km`;
}

/**
 * Where a visit ended compared with its customer's billing address, for the badge
 * next to the map: Travelling (not checked out), At customer (within
 * AT_CUSTOMER_METERS) or far from the address. Null when the address has no coordinates.
 */
export function arrivalStatus(stop, location) {
    if (!stop || !location || location.latitude == null || location.longitude == null) {
        return null;
    }
    if (isApproximate(location)) {
        return { kind: 'approx', label: `Lead location approximate (${location.level} level)` };
    }
    if (stop.checkOutLatitude == null || stop.checkOutLongitude == null) {
        return { kind: 'travelling', label: 'Not checked out yet' };
    }
    const meters = distanceMeters(
        { lat: Number(stop.checkOutLatitude), lng: Number(stop.checkOutLongitude) },
        { lat: Number(location.latitude), lng: Number(location.longitude) }
    );
    return meters <= AT_CUSTOMER_METERS
        ? { kind: 'at', label: `At lead (${formatDistance(meters)})` }
        : { kind: 'far', label: `${formatDistance(meters)} from address` };
}

/**
 * Map level for Salesforce's Lead.GeocodeAccuracy: exact, pin, area, city or state.
 * Blank (coordinates entered by hand) counts as exact.
 */
export function locationLevel(geocodeAccuracy) {
    switch (geocodeAccuracy) {
        case 'Zip':
            return 'pin';
        case 'Neighborhood':
            return 'area';
        case 'City':
        case 'County':
        case 'Unknown':
            return 'city';
        case 'State':
            return 'state';
        default:
            return 'exact';
    }
}

function isApproximate(location) {
    return !!location && !!APPROX_RADIUS_M[location.level];
}

/** North-east and south-west corners of an approximate address circle, for fitting the map to it. */
function circleCorners(point) {
    const radius = APPROX_RADIUS_M[point.location.level];
    const dLat = radius / 111320;
    const dLng = radius / (111320 * Math.max(0.1, Math.cos((point.lat * Math.PI) / 180)));
    return [
        { lat: point.lat + dLat, lng: point.lng + dLng },
        { lat: point.lat - dLat, lng: point.lng - dLng }
    ];
}

function escapeHtml(value) {
    return String(value == null ? '' : value)
        .replace(/&/g, '&amp;')
        .replace(/</g, '&lt;')
        .replace(/>/g, '&gt;')
        .replace(/"/g, '&quot;')
        .replace(/'/g, '&#39;');
}

function place(address, latitude, longitude) {
    if (address) {
        return address;
    }
    if (latitude == null || longitude == null) {
        return '';
    }
    return `${Number(latitude).toFixed(5)}, ${Number(longitude).toFixed(5)}`;
}

function formatTime(value) {
    return value ? new Date(value).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : '';
}