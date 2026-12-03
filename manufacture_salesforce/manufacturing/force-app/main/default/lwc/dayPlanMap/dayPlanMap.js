import { LightningElement, api, wire } from 'lwc';
import { getRecord } from 'lightning/uiRecordApi';
import { refreshApex } from '@salesforce/apex';
import getPlanVisits from '@salesforce/apex/DayPlanController.getPlanVisits';
import getPlanCheckIns from '@salesforce/apex/DayPlanController.getPlanCheckIns';
import TOTAL_VISITS_FIELD from '@salesforce/schema/Create_Day_Plan__c.Total_Visits__c';
import VISITS_COMPLETED_FIELD from '@salesforce/schema/Create_Day_Plan__c.Visits_Completed__c';
import { locationLevel } from 'c/fieldSalesLeafletMap';

// Visit status -> house colour of the shared map (orange Pending, green Completed, grey outside plan).
const PLAN_STATUS = { Planned: 'Pending', Visited: 'Completed' };
const ALL = 'all';

/**
 * The one map of the Day Plan record page (right column), on the shared
 * OpenStreetMap map (c-field-sales-leaflet-map). Two kinds of view:
 *  - All: a house for every address of the day - the plan's Accounts (Billing Address)
 *    and Leads (orange Pending, green Completed) and grey houses for places checked in
 *    outside the plan. No check-in / check-out points.
 *  - Visit n (a card below the map): that check-in's green check-in and red check-out
 *    points joined by a line, and the visited address as a house (no line to it).
 * Each visit card shows check-in / check-out time and place, time spent and km.
 */
export default class DayPlanMap extends LightningElement {
    @api recordId;

    visits = [];
    checkIns = [];
    visitsLoaded = false;
    checkInsLoaded = false;
    errorMessage;
    wiredVisitsResult;
    wiredCheckInsResult;
    lastCounts;
    selectedView = ALL;

    @wire(getPlanVisits, { planId: '$recordId' })
    wiredVisits(result) {
        this.wiredVisitsResult = result;
        if (result.data) {
            this.visits = result.data;
            this.visitsLoaded = true;
        } else if (result.error) {
            this.errorMessage = result.error?.body?.message || 'Could not load the map of this plan.';
            this.visitsLoaded = true;
        }
    }

    @wire(getPlanCheckIns, { planId: '$recordId' })
    wiredCheckIns(result) {
        this.wiredCheckInsResult = result;
        if (result.data) {
            this.checkIns = result.data;
            // The visit shown may be gone after a refresh: fall back to All.
            if (this.selectedView !== ALL && !this.checkIns.some((row) => row.checkInId === this.selectedView)) {
                this.selectedView = ALL;
            }
        }
        // A check-in error only hides the visit buttons; the addresses still show.
        if (result.data || result.error) {
            this.checkInsLoaded = true;
        }
    }

    // Roll-ups change when a visit is added / removed or completed by a check-out: reload then.
    @wire(getRecord, { recordId: '$recordId', fields: [TOTAL_VISITS_FIELD, VISITS_COMPLETED_FIELD] })
    wiredPlan({ data }) {
        if (!data) {
            return;
        }
        const counts = `${data.fields.Total_Visits__c.value}|${data.fields.Visits_Completed__c.value}`;
        if (this.lastCounts !== undefined && counts !== this.lastCounts) {
            this.handleRefresh();
        }
        this.lastCounts = counts;
    }

    handleRefresh() {
        if (this.wiredVisitsResult) {
            refreshApex(this.wiredVisitsResult);
        }
        if (this.wiredCheckInsResult) {
            refreshApex(this.wiredCheckInsResult);
        }
    }

    handleAllClick() {
        this.selectedView = ALL;
    }

    handleVisitClick(event) {
        this.selectedView = event.currentTarget.dataset.id;
    }

    get loading() {
        return !this.visitsLoaded || !this.checkInsLoaded;
    }

    get isAllView() {
        return this.selectedView === ALL;
    }

    get selectedCheckIn() {
        return this.checkIns.find((row) => row.checkInId === this.selectedView);
    }

    // ------------------------------------------------------------ Addresses (houses)

    get plannedByRecord() {
        const byRecord = new Map();
        this.visits.forEach((visit) => byRecord.set(visit.recordId, visit));
        return byRecord;
    }

    /** Every address of the day: planned (numbered, coloured by status) + outside the plan (grey). */
    get allLocations() {
        const locations = this.visits
            .filter((visit) => visit.latitude != null && visit.longitude != null)
            .map((visit) => ({
                accountId: visit.recordId,
                accountName: `${visit.serialNumber}. ${visit.name}`,
                objectApiName: visit.objectApiName,
                address: visit.address || '',
                latitude: visit.latitude,
                longitude: visit.longitude,
                planStatus: PLAN_STATUS[visit.status] || null,
                level: locationLevel(visit.geocodeAccuracy)
            }));
        const shown = new Set(this.visits.map((visit) => visit.recordId));
        this.checkIns.forEach((row) => {
            if (row.customerId && !shown.has(row.customerId) && row.customerLatitude != null && row.customerLongitude != null) {
                shown.add(row.customerId);
                locations.push(this.outsideLocation(row));
            }
        });
        return locations;
    }

    outsideLocation(row) {
        return {
            accountId: row.customerId,
            accountName: `${row.customerName} (outside plan)`,
            objectApiName: row.objectApiName,
            address: row.customerAddress || '',
            latitude: row.customerLatitude,
            longitude: row.customerLongitude,
            planStatus: null,
            level: locationLevel(row.customerGeocodeAccuracy)
        };
    }

    /** The visited address of one check-in, as a house. */
    visitLocation(row) {
        const planned = this.plannedByRecord.get(row.customerId);
        if (planned) {
            if (planned.latitude == null || planned.longitude == null) {
                return null;
            }
            return {
                accountId: planned.recordId,
                accountName: `${planned.serialNumber}. ${planned.name}`,
                objectApiName: planned.objectApiName,
                address: planned.address || '',
                latitude: planned.latitude,
                longitude: planned.longitude,
                planStatus: PLAN_STATUS[planned.status] || null,
                level: locationLevel(planned.geocodeAccuracy)
            };
        }
        if (row.customerLatitude == null || row.customerLongitude == null) {
            return null;
        }
        return this.outsideLocation(row);
    }

    // ------------------------------------------------------------ What the map draws

    get mapLocations() {
        if (this.isAllView) {
            return this.allLocations;
        }
        const row = this.selectedCheckIn;
        const location = row ? this.visitLocation(row) : null;
        return location ? [location] : [];
    }

    /** All: no points. Visit n: its check-in and check-out joined by a line, no line to the house. */
    get mapStops() {
        if (this.isAllView) {
            return [];
        }
        const row = this.selectedCheckIn;
        if (!row || (row.checkInLatitude == null && row.checkOutLatitude == null)) {
            return [];
        }
        // Without customerId the map does not join the points to the address.
        return [{ ...row, customerId: null, sequence: row.sequence }];
    }

    get hasMapContent() {
        return this.mapLocations.length > 0 || this.mapStops.length > 0;
    }

    get emptyText() {
        return this.isAllView ? 'No address of this day has a location on the map yet.' : 'This visit has no check-in location to show.';
    }

    // ------------------------------------------------------------ Header, buttons, info

    get addressCountLabel() {
        const count = this.allLocations.length;
        return `${count} address${count === 1 ? '' : 'es'}`;
    }

    get visitCountLabel() {
        const count = this.checkIns.length;
        return `${count} visit${count === 1 ? '' : 's'}`;
    }

    get totalKm() {
        return this.checkIns.reduce((sum, row) => sum + (Number(row.distanceKm) || 0), 0);
    }

    get allButtonClass() {
        return this.isAllView ? 'all-btn all-btn_active' : 'all-btn';
    }

    get allPressed() {
        return String(this.isAllView);
    }

    /** One card per check-in below the map; clicking it shows that visit on the map. */
    get visitCards() {
        const planned = this.plannedByRecord;
        return this.checkIns.map((row) => {
            const selected = row.checkInId === this.selectedView;
            const isPlanned = planned.has(row.customerId);
            const minutes =
                row.checkInTime && row.checkOutTime ? Math.round((new Date(row.checkOutTime) - new Date(row.checkInTime)) / 60000) : null;
            return {
                ...row,
                icon: row.objectApiName === 'Lead' ? 'standard:lead' : 'standard:account',
                checkInPlace: row.checkInAddress || 'Location not named',
                checkOutPlace: row.checkOutAddress || 'Location not named',
                planTag: isPlanned ? 'Planned' : 'Outside plan',
                planTagClass: isPlanned ? 'tag tag_planned' : 'tag tag_outside',
                duration: minutes == null ? null : `${minutes} min`,
                hasKm: row.checkOutTime && row.distanceKm != null,
                pressed: String(selected),
                className: selected ? 'visit-card visit-card_active' : 'visit-card'
            };
        });
    }

    get hasVisitCards() {
        return this.checkIns.length > 0;
    }

    get addressLegendLabel() {
        return this.selectedCheckIn?.objectApiName === 'Lead' ? 'Lead address' : 'Billing address';
    }
    get missingNames() {
        if (this.loading) {
            return null;
        }
        const names = this.visits.filter((visit) => visit.latitude == null || visit.longitude == null).map((visit) => visit.name);
        return names.length ? names.join(', ') : null;
    }
}