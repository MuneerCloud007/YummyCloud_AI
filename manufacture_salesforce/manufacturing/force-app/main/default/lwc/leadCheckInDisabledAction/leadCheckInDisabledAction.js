import { LightningElement, api, wire } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { getRecord, getFieldValue } from 'lightning/uiRecordApi';
import USER_ID from '@salesforce/user/Id';
import OPEN_LEAD from '@salesforce/schema/User.Open_Check_In_Lead__c';

/**
 * Lead quick action shown instead of Check In while the user is checked in at
 * another lead. It only explains why; no location is read and nothing is saved.
 */
export default class LeadCheckInDisabledAction extends LightningElement {
    @api recordId;

    openLeadId;

    @wire(getRecord, { recordId: USER_ID, fields: [OPEN_LEAD] })
    wiredUser({ data }) {
        if (data) {
            this.openLeadId = getFieldValue(data, OPEN_LEAD);
        }
    }

    get openLeadUrl() {
        return this.openLeadId ? `/lightning/r/Lead/${this.openLeadId}/view` : null;
    }

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }
}