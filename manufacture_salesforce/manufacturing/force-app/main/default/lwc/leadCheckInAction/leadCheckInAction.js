import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';

/**
 * Lead quick action: Check In. Logic lives in c-lead-check-in-travel. The header button
 * and the Lead components refresh from the record (Lead.Check_In_Action__c).
 */
export default class LeadCheckInAction extends LightningElement {
    @api recordId;

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }
}