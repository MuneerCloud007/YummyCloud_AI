import { api } from 'lwc';
import LightningModal from 'lightning/modal';
import removeVisit from '@salesforce/apex/DayPlanController.removeVisit';

const ICONS = { Account: 'standard:account', Lead: 'standard:lead' };

/**
 * "Remove Visit" confirm window, opened by the ✕ of a Pending row in Today's Visits
 * (c-day-plan-visits). Only the Day Plan Visit is deleted, never the Account / Lead.
 * Closes with true when the visit was removed.
 */
export default class DayPlanRemoveVisit extends LightningModal {
    @api visitId;
    @api name;
    @api objectApiName;
    @api address;

    removing = false;
    errorMessage;

    get icon() {
        return ICONS[this.objectApiName] || 'standard:location';
    }

    get question() {
        return `Do you want to remove this ${this.objectApiName || 'record'} from the plan?`;
    }

    get note() {
        return `Only the visit is removed. The ${this.objectApiName || 'record'} itself is not deleted.`;
    }

    get removeLabel() {
        return this.removing ? 'Removing…' : 'Remove';
    }

    handleCancel() {
        this.close(false);
    }

    async handleRemove() {
        this.removing = true;
        this.errorMessage = undefined;
        this.disableClose = true;
        try {
            await removeVisit({ visitId: this.visitId });
            this.disableClose = false;
            this.close(true);
        } catch (error) {
            this.errorMessage = error?.body?.message || 'The visit could not be removed.';
            this.disableClose = false;
            this.removing = false;
        }
    }
}