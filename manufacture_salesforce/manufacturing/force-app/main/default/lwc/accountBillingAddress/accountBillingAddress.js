import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import BILLING_STREET from '@salesforce/schema/Account.BillingStreet';
import BILLING_CITY from '@salesforce/schema/Account.BillingCity';
import BILLING_STATE from '@salesforce/schema/Account.BillingState';
import BILLING_POSTAL_CODE from '@salesforce/schema/Account.BillingPostalCode';
import BILLING_COUNTRY from '@salesforce/schema/Account.BillingCountry';

const FIELDS = [BILLING_STREET, BILLING_CITY, BILLING_STATE, BILLING_POSTAL_CODE, BILLING_COUNTRY];

/** A permanent Account-page card for the standard Billing Address compound field. */
export default class AccountBillingAddress extends LightningElement {
    @api recordId;

    account;
    isEditing = false;

    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredAccount({ data }) {
        if (data) {
            this.account = data;
        }
    }

    get street() {
        return getFieldValue(this.account, BILLING_STREET);
    }

    get city() {
        return getFieldValue(this.account, BILLING_CITY);
    }

    get state() {
        return getFieldValue(this.account, BILLING_STATE);
    }

    get postalCode() {
        return getFieldValue(this.account, BILLING_POSTAL_CODE);
    }

    get country() {
        return getFieldValue(this.account, BILLING_COUNTRY);
    }

    get hasBillingAddress() {
        return [this.street, this.city, this.state, this.postalCode, this.country].some((value) => !!value);
    }

    handleEdit() {
        this.isEditing = true;
    }

    handleCancel() {
        this.isEditing = false;
    }

    async handleSuccess() {
        this.isEditing = false;
        await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        this.dispatchEvent(new ShowToastEvent({ title: 'Billing Address updated', variant: 'success' }));
    }
}