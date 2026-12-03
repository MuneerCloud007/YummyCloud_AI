import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import CHECK_IN_LAT from '@salesforce/schema/Check_In__c.Device_Check_In_Latitude__c';
import CHECK_IN_LON from '@salesforce/schema/Check_In__c.Device_Check_In_Longitude__c';
import CHECK_OUT_LAT from '@salesforce/schema/Check_In__c.Device_Check_Out_Latitude__c';
import CHECK_OUT_LON from '@salesforce/schema/Check_In__c.Device_Check_Out_Longitude__c';
import CHECK_IN_TIME from '@salesforce/schema/Check_In__c.Check_In_Time__c';
import CHECK_OUT_TIME from '@salesforce/schema/Check_In__c.Check_Out_Time__c';
import CHECK_IN_ADDRESS from '@salesforce/schema/Check_In__c.Check_In_Address__c';
import CHECK_OUT_ADDRESS from '@salesforce/schema/Check_In__c.Check_Out_Address__c';
import CHECK_IN_ACCURACY from '@salesforce/schema/Check_In__c.Check_In_Accuracy_M__c';
import CHECK_OUT_ACCURACY from '@salesforce/schema/Check_In__c.Check_Out_Accuracy_M__c';
import CHECK_IN_SOURCE from '@salesforce/schema/Check_In__c.Check_In_Location_Source__c';
import CHECK_OUT_SOURCE from '@salesforce/schema/Check_In__c.Check_Out_Location_Source__c';
import NAME from '@salesforce/schema/Check_In__c.Name';
import TRAVEL_NOTE from '@salesforce/schema/Check_In__c.TravelNote__c';
import DISTANCE from '@salesforce/schema/Check_In__c.Distance_Travelled_Km__c';
import EXPENSE from '@salesforce/schema/Check_In__c.Travel_Expense__c';
import LEAD_ID from '@salesforce/schema/Check_In__c.Lead__c';
import LEAD_NAME from '@salesforce/schema/Check_In__c.Lead__r.Name';
import LEAD_LAT from '@salesforce/schema/Check_In__c.Lead_Latitude_Snapshot__c';
import LEAD_LON from '@salesforce/schema/Check_In__c.Lead_Longitude_Snapshot__c';
import LEAD_ADDRESS from '@salesforce/schema/Check_In__c.Lead_Address_Snapshot__c';
import LEAD_ACCURACY from '@salesforce/schema/Check_In__c.Lead_Geocode_Accuracy__c';
import ACCOUNT_ID from '@salesforce/schema/Check_In__c.Account__c';
import ACCOUNT_NAME from '@salesforce/schema/Check_In__c.Account__r.Name';
import ACCOUNT_LAT from '@salesforce/schema/Check_In__c.Account_Latitude_Snapshot__c';
import ACCOUNT_LON from '@salesforce/schema/Check_In__c.Account_Longitude_Snapshot__c';
import ACCOUNT_ADDRESS from '@salesforce/schema/Check_In__c.Account_Address_Snapshot__c';
import ACCOUNT_ACCURACY from '@salesforce/schema/Check_In__c.Account_Geocode_Accuracy__c';
import { arrivalStatus, locationLevel } from 'c/fieldSalesLeafletMap';

const FIELDS = [
    CHECK_IN_LAT,
    CHECK_IN_LON,
    CHECK_OUT_LAT,
    CHECK_OUT_LON,
    CHECK_IN_TIME,
    CHECK_OUT_TIME,
    CHECK_IN_ADDRESS,
    CHECK_OUT_ADDRESS,
    CHECK_IN_ACCURACY,
    CHECK_OUT_ACCURACY,
    CHECK_IN_SOURCE,
    CHECK_OUT_SOURCE,
    NAME,
    TRAVEL_NOTE,
    DISTANCE,
    EXPENSE,
    LEAD_ID,
    LEAD_NAME,
    LEAD_LAT,
    LEAD_LON,
    LEAD_ADDRESS,
    LEAD_ACCURACY,
    ACCOUNT_ID,
    ACCOUNT_NAME,
    ACCOUNT_LAT,
    ACCOUNT_LON,
    ACCOUNT_ADDRESS,
    ACCOUNT_ACCURACY
];

const GREEN = '#2e844a';
const RED = '#ba0517';
const FAR_APART_METERS = 1000;

/**
 * Shows where the salesperson actually was (device GPS) at check-in and check-out,
 * and the lead's address as it was at check-in, on the shared Leaflet map
 * (c-field-sales-leaflet-map). Distances between them are shown on the map lines.
 */
export default class LeadCheckInVisitMap extends LightningElement {
    @api recordId;

    record;
    errorMessage;
    selectedMarkerValue;
    /** This visit in the shape the shared map expects; replaced only when the record changes. */
    mapStops = [];
    /** The lead's address for the map (empty when it had no coordinates). */
    mapLocations = [];

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredRecord({ data, error }) {
        if (data) {
            this.record = data;
            this.errorMessage = undefined;
            this.mapStops = [this.toStop(data)];
            this.mapLocations = this.toLocations(data);
        } else if (error) {
            this.record = undefined;
            this.errorMessage = 'Unable to load visit locations.';
            this.mapStops = [];
            this.mapLocations = [];
        }
    }

    toStop(record) {
        const value = (field) => getFieldValue(record, field);
        return {
            sequence: 1,
            checkInId: this.recordId,
            checkInName: value(NAME),
            customerId: value(ACCOUNT_ID) || value(LEAD_ID),
            customerName: value(ACCOUNT_NAME) || value(LEAD_NAME),
            distanceKm: value(DISTANCE),
            expense: value(EXPENSE),
            travelNote: value(TRAVEL_NOTE),
            checkInTime: value(CHECK_IN_TIME),
            checkInLatitude: value(CHECK_IN_LAT),
            checkInLongitude: value(CHECK_IN_LON),
            checkInAddress: value(CHECK_IN_ADDRESS),
            checkOutTime: value(CHECK_OUT_TIME),
            checkOutLatitude: value(CHECK_OUT_LAT),
            checkOutLongitude: value(CHECK_OUT_LON),
            checkOutAddress: value(CHECK_OUT_ADDRESS)
        };
    }

    toLocations(record) {
        const value = (field) => getFieldValue(record, field);
        const isAccount = !!value(ACCOUNT_ID);
        const latitude = value(isAccount ? ACCOUNT_LAT : LEAD_LAT);
        const longitude = value(isAccount ? ACCOUNT_LON : LEAD_LON);
        if (latitude == null || longitude == null) {
            return [];
        }
        return [
            {
                accountId: value(isAccount ? ACCOUNT_ID : LEAD_ID),
                accountName: value(isAccount ? ACCOUNT_NAME : LEAD_NAME),
                objectApiName: isAccount ? 'Account' : 'Lead',
                address: value(isAccount ? ACCOUNT_ADDRESS : LEAD_ADDRESS) || '',
                latitude,
                longitude,
                planStatus: null,
                level: locationLevel(value(isAccount ? ACCOUNT_ACCURACY : LEAD_ACCURACY))
            }
        ];
    }

    // ------------------------------------------------------------ Points

    get checkIn() {
        return this.point('checkin', 'Check-in', GREEN, CHECK_IN_LAT, CHECK_IN_LON, CHECK_IN_TIME, CHECK_IN_ADDRESS, CHECK_IN_ACCURACY, CHECK_IN_SOURCE);
    }

    get checkOut() {
        return this.point('checkout', 'Check-out', RED, CHECK_OUT_LAT, CHECK_OUT_LON, CHECK_OUT_TIME, CHECK_OUT_ADDRESS, CHECK_OUT_ACCURACY, CHECK_OUT_SOURCE);
    }

    get points() {
        return [this.checkIn, this.checkOut].filter((p) => !!p);
    }

    point(value, label, color, latField, lonField, timeField, addressField, accuracyField, sourceField) {
        if (!this.record) {
            return null;
        }
        const latitude = getFieldValue(this.record, latField);
        const longitude = getFieldValue(this.record, lonField);
        if (latitude == null || longitude == null) {
            return null;
        }
        const time = getFieldValue(this.record, timeField);
        const address = getFieldValue(this.record, addressField);
        const accuracy = getFieldValue(this.record, accuracyField);
        const source = getFieldValue(this.record, sourceField);
        const quality = [accuracy == null ? null : `±${Math.round(accuracy)} m`, source].filter((part) => !!part).join(' · ');
        return {
            value,
            label,
            latitude,
            longitude,
            address: address || 'Looking up place name…',
            timeLabel: formatTime(time),
            quality,
            mapUrl: `https://www.google.com/maps/search/?api=1&query=${latitude},${longitude}`,
            dotClass: `dot ${value === 'checkin' ? 'dot-in' : 'dot-out'}`,
            rowClass: `point-row${this.selectedMarkerValue === value ? ' point-row_selected' : ''}`,
            color
        };
    }

    // ------------------------------------------------------------ Map

    get isLoading() {
        return !this.record && !this.errorMessage;
    }

    get hasMarkers() {
        return this.points.length > 0;
    }

    /** The lead had no map coordinates at check-in, so only the visit's GPS points are drawn. */
    get noLeadLocation() {
        return !!this.record && this.mapLocations.length === 0;
    }

    get notCheckedOut() {
        return !!this.record && !!this.checkIn && !this.checkOut;
    }

    get gapMeters() {
        if (!this.checkIn || !this.checkOut) {
            return null;
        }
        return haversineKm(this.checkIn, this.checkOut) * 1000;
    }

    get hasGap() {
        return this.gapMeters != null;
    }

    get gapLabel() {
        const meters = this.gapMeters;
        if (meters == null) {
            return '';
        }
        return meters < FAR_APART_METERS ? `${Math.round(meters)} m apart` : `${(meters / 1000).toFixed(1)} km apart`;
    }

    get gapClass() {
        return `gap ${this.gapMeters >= FAR_APART_METERS ? 'gap_far' : 'gap_near'}`;
    }

    /** Where the visit ended compared with the lead's address. */
    get arrival() {
        return this.mapStops.length ? arrivalStatus(this.mapStops[0], this.mapLocations[0]) : null;
    }

    get arrivalLabel() {
        return this.arrival ? this.arrival.label : '';
    }

    get arrivalClass() {
        return this.arrival ? `arrival arrival_${this.arrival.kind}` : '';
    }

    get gapTitle() {
        return this.gapMeters >= FAR_APART_METERS
            ? 'Check-out was recorded far from check-in. Verify this visit.'
            : 'Check-in and check-out were recorded close together.';
    }

    // ------------------------------------------------------------ Handlers

    /** Clicking a marker highlights its row below the map. */
    handleMarkerClick(event) {
        this.selectedMarkerValue = event.detail.kind === 'in' ? 'checkin' : 'checkout';
    }

    /** Clicking a row opens that location's popup on the map. */
    handlePointClick(event) {
        const value = event.currentTarget.dataset.value;
        this.selectedMarkerValue = value;
        const map = this.template.querySelector('c-field-sales-leaflet-map');
        if (map) {
            map.openPopup(this.recordId, value === 'checkin' ? 'in' : 'out');
        }
    }

    /** The external map link should open Google Maps without also selecting the row. */
    stopPropagation(event) {
        event.stopPropagation();
    }
}

function formatTime(value) {
    return value ? new Date(value).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : '';
}

function haversineKm(a, b) {
    const toRad = (deg) => (deg * Math.PI) / 180;
    const dLat = toRad(b.latitude - a.latitude);
    const dLon = toRad(b.longitude - a.longitude);
    const h = Math.sin(dLat / 2) ** 2 + Math.cos(toRad(a.latitude)) * Math.cos(toRad(b.latitude)) * Math.sin(dLon / 2) ** 2;
    return 2 * 6371 * Math.atan2(Math.sqrt(Math.min(1, h)), Math.sqrt(Math.max(0, 1 - h)));
}