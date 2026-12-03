import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import CHECK_IN_ACTION from '@salesforce/schema/Lead.Check_In_Action__c';
import getMyCheckIns from '@salesforce/apex/LeadCheckInController.getMyCheckIns';
import FORM_FACTOR from '@salesforce/client/formFactor';

const DATE_TIME = { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' };

const COLUMNS = [
    {
        label: 'Check In Number',
        fieldName: 'recordUrl',
        type: 'url',
        typeAttributes: { label: { fieldName: 'name' }, target: '_self' }
    },
    {
        label: 'Check Out Location',
        fieldName: 'checkOutMapUrl',
        type: 'url',
        wrapText: true,
        typeAttributes: { label: { fieldName: 'checkOutPlace' }, target: '_blank' }
    },
    { label: 'Check In Time', fieldName: 'checkInTime', type: 'date', typeAttributes: DATE_TIME },
    { label: 'Check Out Time', fieldName: 'checkOutTime', type: 'date', typeAttributes: DATE_TIME },
    {
        label: 'Distance Travelled (Km)',
        fieldName: 'distanceKm',
        type: 'number',
        typeAttributes: { minimumFractionDigits: 2, maximumFractionDigits: 2 },
        cellAttributes: { alignment: 'left' }
    },
    {
        label: 'Travel Expense',
        fieldName: 'travelExpense',
        type: 'currency',
        typeAttributes: { currencyCode: 'INR' },
        cellAttributes: { alignment: 'left' }
    }
];

/**
 * Check-Ins tab on the Lead page: only the logged-in user's own check-ins at
 * this lead, newest first. Reloads after Check In / Check Out.
 */
export default class LeadMyCheckIns extends LightningElement {
    @api recordId;

    columns = COLUMNS;
    rows = [];
    loaded = false;
    errorMessage;
    checkInAction;

    connectedCallback() {
        this.load();
    }

    /** Check In / Check Out refresh this Lead; reload when the user's check-in state changes. */
    @wire(getRecord, { recordId: '$recordId', fields: [CHECK_IN_ACTION] })
    wiredAction({ data }) {
        if (!data) {
            return;
        }
        const action = getFieldValue(data, CHECK_IN_ACTION);
        if (this.checkInAction !== undefined && action !== this.checkInAction) {
            this.load();
        }
        this.checkInAction = action;
    }

    /** Always read fresh from the server (no client-side caching). */
    async load() {
        try {
            const records = await getMyCheckIns({ leadId: this.recordId });
            this.rows = records.map((r) => ({
                ...r,
                recordUrl: `/lightning/r/Check_In__c/${r.id}/view`,
                checkOutMapUrl:
                    r.checkOutLatitude != null && r.checkOutLongitude != null
                        ? `https://www.google.com/maps/search/?api=1&query=${r.checkOutLatitude},${r.checkOutLongitude}`
                        : null,
                checkOutPlace: r.checkOutAddress || (r.checkOutLatitude != null ? 'View on map' : '')
            }));
            this.errorMessage = undefined;
        } catch (error) {
            this.rows = [];
            this.errorMessage = error && error.body && error.body.message ? error.body.message : 'Unable to load check-ins.';
        } finally {
            this.loaded = true;
        }
    }

    get title() {
        return `My Check-Ins (${this.rows.length})`;
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    /** Phones get a card per check-in; a 6-column table is unreadable on a narrow screen. */
    get isPhone() {
        return FORM_FACTOR === 'Small';
    }

    get showTable() {
        return this.hasRows && !this.isPhone;
    }

    get showCards() {
        return this.hasRows && this.isPhone;
    }

    get isEmpty() {
        return this.loaded && !this.errorMessage && this.rows.length === 0;
    }

    handleRefresh() {
        this.load();
    }
}