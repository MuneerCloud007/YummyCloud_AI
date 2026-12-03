import { LightningElement, api } from 'lwc';
import getMyCheckIns from '@salesforce/apex/AccountCheckInController.getMyCheckIns';

const DATE_TIME = { day: '2-digit', month: 'short', year: 'numeric', hour: '2-digit', minute: '2-digit' };
const COLUMNS = [
    { label: 'Check-In', fieldName: 'recordUrl', type: 'url', typeAttributes: { label: { fieldName: 'name' }, target: '_self' } },
    { label: 'Status', fieldName: 'status' },
    { label: 'Check-In Time', fieldName: 'checkInTime', type: 'date', typeAttributes: DATE_TIME },
    { label: 'Check-Out Time', fieldName: 'checkOutTime', type: 'date', typeAttributes: DATE_TIME },
    { label: 'Distance (Km)', fieldName: 'distanceKm', type: 'number', typeAttributes: { minimumFractionDigits: 2, maximumFractionDigits: 2 } },
    { label: 'Travel Expense', fieldName: 'travelExpense', type: 'currency', typeAttributes: { currencyCode: 'INR' } }
];

/** The Account equivalent of the Lead Check-Ins tab, limited to the viewing user's visits. */
export default class AccountMyCheckIns extends LightningElement {
    @api recordId;
    columns = COLUMNS;
    rows = [];
    errorMessage;

    connectedCallback() {
        this.load();
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    async load() {
        try {
            const records = await getMyCheckIns({ accountId: this.recordId });
            this.rows = records.map((record) => ({ ...record, recordUrl: `/lightning/r/Check_In__c/${record.id}/view` }));
            this.errorMessage = undefined;
        } catch (error) {
            this.rows = [];
            this.errorMessage = error?.body?.message || 'Unable to load check-ins.';
        }
    }
}