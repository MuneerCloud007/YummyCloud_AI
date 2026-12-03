import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { refreshApex } from '@salesforce/apex';
import getPlanCheckIns from '@salesforce/apex/DayPlanController.getPlanCheckIns';

const ICONS = { Account: 'standard:account', Lead: 'standard:lead' };

function googleMapsUrl(latitude, longitude) {
    if (latitude == null || longitude == null) {
        return null;
    }
    // Google Maps at the exact check-in / check-out point (opens the app on phones).
    return `https://www.google.com/maps/search/?api=1&query=${latitude},${longitude}`;
}

/**
 * "Today Check-Ins" sub-tab of the Day Plan Details tab (inside c-day-plan-detail-tabs): every
 * check-in and check-out the plan's Assigned To user made on the plan date, planned or not.
 * Tables only: the points are drawn on the page's one map (c-day-plan-map, right column).
 * No status here: Today's Visits shows which planned stops are completed.
 */
export default class DayPlanCheckIns extends NavigationMixin(LightningElement) {
    @api recordId;

    checkIns = [];
    loading = true;
    errorMessage;
    wiredResult;

    @wire(getPlanCheckIns, { planId: '$recordId' })
    wiredCheckIns(result) {
        this.wiredResult = result;
        if (result.data) {
            this.checkIns = result.data;
            this.errorMessage = undefined;
            this.loading = false;
        } else if (result.error) {
            this.errorMessage = result.error?.body?.message || 'Could not load the check-ins of this day.';
            this.loading = false;
        }
    }

    get hasCheckIns() {
        return this.checkIns.length > 0;
    }

    get checkInCount() {
        return this.checkIns.length;
    }

    get checkInCountLabel() {
        return `${this.checkInCount} check-in${this.checkInCount === 1 ? '' : 's'}`;
    }

    get checkedOutLabel() {
        const out = this.checkIns.filter((row) => row.checkOutTime).length;
        return `${out} checked out`;
    }

    get totalKm() {
        return this.checkIns.reduce((sum, row) => sum + (Number(row.distanceKm) || 0), 0);
    }

    get totalExpense() {
        return this.checkIns.reduce((sum, row) => sum + (Number(row.expense) || 0), 0);
    }

    get rows() {
        return this.checkIns.map((row) => ({
            ...row,
            icon: ICONS[row.objectApiName] || 'standard:location',
            recordUrl: row.customerId ? `/lightning/r/${row.objectApiName}/${row.customerId}/view` : null,
            checkInPlace: row.checkInAddress || (row.checkInLatitude != null ? 'Open location' : 'No location'),
            checkInUrl: googleMapsUrl(row.checkInLatitude, row.checkInLongitude),
            checkOutPlace: row.checkOutAddress || (row.checkOutLatitude != null ? 'Open location' : 'No location'),
            checkOutUrl: googleMapsUrl(row.checkOutLatitude, row.checkOutLongitude),
            hasKm: row.checkOutTime && row.distanceKm != null
        }));
    }

    // Also refreshes the sub-tab count and the map: they read the same cached check-ins.
    handleRefresh() {
        refreshApex(this.wiredResult);
    }

    handleNameClick(event) {
        event.preventDefault();
        const { id, object } = event.currentTarget.dataset;
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: id, objectApiName: object, actionName: 'view' }
        });
    }
}