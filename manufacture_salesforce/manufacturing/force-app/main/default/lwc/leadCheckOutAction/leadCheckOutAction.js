import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';

/**
 * Lead quick action: Check Out. Logic lives in c-lead-check-in-travel. The header button
 * and the Lead components refresh from the record (Lead.Check_In_Action__c).
 */
export default class LeadCheckOutAction extends LightningElement {
    @api recordId;

    handleClose() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }
}