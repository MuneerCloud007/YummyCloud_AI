import { LightningElement } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import TIME_ZONE from '@salesforce/i18n/timeZone';
import LOCALE from '@salesforce/i18n/locale';
import FORM_FACTOR from '@salesforce/client/formFactor';
import CURRENT_USER_ID from '@salesforce/user/Id';
import getVisitOption from '@salesforce/apex/DayPlanController.getVisitOption';
import createPlan from '@salesforce/apex/DayPlanController.createPlan';

const OBJECTS = {
    Account: { apiName: 'Account', label: 'Accounts', icon: 'standard:account' },
    Lead: { apiName: 'Lead', label: 'Leads', icon: 'standard:lead' }
};

/** Today's date (YYYY-MM-DD) in the user's Salesforce time zone. */
function todayInUserTimeZone() {
    return new Intl.DateTimeFormat('en-CA', { timeZone: TIME_ZONE, year: 'numeric', month: '2-digit', day: '2-digit' }).format(new Date());
}

/**
 * New Day Plan modal, opened by the New button of Day Plan (through the
 * dayPlanNewOverride Aura wrapper). Plan Date + Assigned To, and a combined
 * Account / Lead picker that adds as many stops as needed. Status is shown disabled:
 * a new plan is always Pending.
 */
export default class DayPlanNew extends NavigationMixin(LightningElement) {
    today = todayInUserTimeZone();
    planDate = this.today;
    assignedToId = CURRENT_USER_ID;
    currentObjectName = 'Account';
    menuOpen = false;
    pickerKey = 0;
    visits = [];
    saving = false;
    errorMessage;

    objectOptions = [OBJECTS.Account, OBJECTS.Lead];
    statusOptions = [{ label: 'Pending', value: 'Pending' }];
    userFilter = { criteria: [{ fieldPath: 'IsActive', operator: 'eq', value: true }] };
    leadFilter = { criteria: [{ fieldPath: 'IsConverted', operator: 'eq', value: false }] };
    accountDisplayInfo = { additionalFields: ['BillingCity'] };
    leadDisplayInfo = { additionalFields: ['Company'] };

    get modalClass() {
        // Phones get a full-screen layout; the CSS also does this for any narrow window.
        return `slds-modal slds-fade-in-open day-plan-modal${FORM_FACTOR === 'Small' ? ' is-phone' : ''}`;
    }

    /** Plan date as e.g. "Thu, 15 Oct 2026" (date only, so formatted in UTC to avoid a day shift). */
    get planDateLabel() {
        if (!this.planDate) {
            return 'No date';
        }
        return new Intl.DateTimeFormat(LOCALE, {
            weekday: 'short',
            day: 'numeric',
            month: 'short',
            year: 'numeric',
            timeZone: 'UTC'
        }).format(new Date(`${this.planDate}T00:00:00Z`));
    }

    get currentObject() {
        return OBJECTS[this.currentObjectName];
    }

    get isAccount() {
        return this.currentObjectName === 'Account';
    }

    get switcherTitle() {
        return `Searching ${this.currentObject.label}. Click to switch.`;
    }

    get menuExpanded() {
        return String(this.menuOpen);
    }

    get pickerKeys() {
        return [`picker-${this.pickerKey}`];
    }

    get objectOptionRows() {
        return this.objectOptions.map((option) => ({
            ...option,
            selected: option.apiName === this.currentObjectName,
            ariaSelected: String(option.apiName === this.currentObjectName)
        }));
    }

    get hasVisits() {
        return this.visits.length > 0;
    }

    get visitCountLabel() {
        const count = this.visits.length;
        return count === 1 ? '1 visit' : `${count} visits`;
    }

    get visitRows() {
        const last = this.visits.length - 1;
        return this.visits.map((visit, index) => ({
            ...visit,
            index,
            number: index + 1,
            isFirst: index === 0,
            isLast: index === last,
            icon: OBJECTS[visit.objectApiName].icon
        }));
    }

    toggleMenu() {
        this.menuOpen = !this.menuOpen;
    }

    handleSwitcherBlur() {
        // Options are picked on mousedown, which fires before this blur.
        this.menuOpen = false;
    }

    handleObjectSelect(event) {
        event.preventDefault();
        this.currentObjectName = event.currentTarget.dataset.object;
        this.menuOpen = false;
        this.pickerKey++;
    }

    handleDateChange(event) {
        this.planDate = event.detail.value;
        this.errorMessage = undefined;
    }

    handleAssignedToChange(event) {
        this.assignedToId = event.detail.recordId;
        this.errorMessage = undefined;
    }

    async handleVisitPicked(event) {
        const recordId = event.detail.recordId;
        if (!recordId) {
            return;
        }
        // Fresh empty search box, so the next Account / Lead can be picked.
        this.pickerKey++;
        if (this.visits.some((visit) => visit.recordId === recordId)) {
            return;
        }
        try {
            const option = await getVisitOption({ recordId });
            if (!this.visits.some((visit) => visit.recordId === recordId)) {
                this.visits = [...this.visits, option];
            }
            this.errorMessage = undefined;
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        }
    }

    handleMoveUp(event) {
        this.moveVisit(Number(event.currentTarget.dataset.index), -1);
    }

    handleMoveDown(event) {
        this.moveVisit(Number(event.currentTarget.dataset.index), 1);
    }

    moveVisit(index, step) {
        const target = index + step;
        if (target < 0 || target >= this.visits.length) {
            return;
        }
        const reordered = [...this.visits];
        [reordered[index], reordered[target]] = [reordered[target], reordered[index]];
        this.visits = reordered;
    }

    handleRemove(event) {
        const recordId = event.currentTarget.dataset.id;
        this.visits = this.visits.filter((visit) => visit.recordId !== recordId);
    }

    handleCancel() {
        this[NavigationMixin.Navigate]({
            type: 'standard__objectPage',
            attributes: { objectApiName: 'Create_Day_Plan__c', actionName: 'home' }
        });
    }

    handleSave() {
        this.save(false);
    }

    handleSaveAndNew() {
        this.save(true);
    }

    async save(andNew) {
        const dateInput = this.template.querySelector('lightning-input');
        if (!dateInput.reportValidity()) {
            return;
        }
        if (!this.hasVisits) {
            this.errorMessage = 'Add at least one Account or Lead to the plan.';
            return;
        }
        this.saving = true;
        this.errorMessage = undefined;
        try {
            const planId = await createPlan({
                planDate: this.planDate,
                assignedToId: this.assignedToId,
                visitRecordIds: this.visits.map((visit) => visit.recordId)
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Day plan created',
                    message: `${this.visits.length} visit(s) planned.`,
                    variant: 'success'
                })
            );
            if (andNew) {
                this.reset();
            } else {
                this[NavigationMixin.Navigate]({
                    type: 'standard__recordPage',
                    attributes: { recordId: planId, objectApiName: 'Create_Day_Plan__c', actionName: 'view' }
                });
            }
        } catch (error) {
            this.errorMessage = this.reduceError(error);
        } finally {
            this.saving = false;
        }
    }

    reset() {
        this.today = todayInUserTimeZone();
        this.planDate = this.today;
        this.assignedToId = CURRENT_USER_ID;
        this.currentObjectName = 'Account';
        this.pickerKey++;
        this.visits = [];
        this.errorMessage = undefined;
    }

    reduceError(error) {
        return error?.body?.message || error?.message || 'Something went wrong. Please try again.';
    }
}