import { LightningElement, api, wire } from 'lwc';
import { NavigationMixin } from 'lightning/navigation';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import TIME_ZONE from '@salesforce/i18n/timeZone';
import getPlanVisits from '@salesforce/apex/DayPlanController.getPlanVisits';
import DayPlanAddVisits from 'c/dayPlanAddVisits';
import DayPlanRemoveVisit from 'c/dayPlanRemoveVisit';
import TOTAL_VISITS_FIELD from '@salesforce/schema/Create_Day_Plan__c.Total_Visits__c';
import VISITS_COMPLETED_FIELD from '@salesforce/schema/Create_Day_Plan__c.Visits_Completed__c';
import NAME_FIELD from '@salesforce/schema/Create_Day_Plan__c.Name';
import PLAN_DATE_FIELD from '@salesforce/schema/Create_Day_Plan__c.Plan_Date__c';
import ASSIGNED_TO_NAME_FIELD from '@salesforce/schema/Create_Day_Plan__c.Assigned_To__r.Name';

const ICONS = { Account: 'standard:account', Lead: 'standard:lead' };

// Day_Plan_Visit__c.Status__c API value -> badge. Visited is set when the user checks in and out there.
const STATUSES = {
    Planned: { label: 'Pending', className: 'status status_pending', title: 'Not checked in and out here yet' },
    Visited: { label: 'Completed', className: 'status status_completed', title: 'Checked in and checked out on the plan date' },
    Skipped: { label: 'Skipped', className: 'status status_skipped', title: 'Skipped' }
};

/**
 * "Today's Visits" section of the Day Plan Details tab (below the fields): the plan's visits
 * in order: S.No, Type, Name (opens the Account / Lead) and Address (opens
 * Google Maps in a new tab). The map is c-day-plan-map in the page sidebar.
 */
export default class DayPlanVisits extends NavigationMixin(LightningElement) {
    @api recordId;

    visits = [];
    loading = true;
    errorMessage;
    wiredVisitsResult;
    lastTotalVisits;

    @wire(getPlanVisits, { planId: '$recordId' })
    wiredVisits(result) {
        this.wiredVisitsResult = result;
        if (result.data) {
            this.visits = result.data;
            this.errorMessage = undefined;
            this.loading = false;
        } else if (result.error) {
            this.errorMessage = result.error?.body?.message || 'Could not load the visits of this plan.';
            this.loading = false;
        }
    }

    // Total Visits / Visits Completed are roll-ups: they change when a visit is added, removed
    // or completed by a check-out, so reload the table then.
    @wire(getRecord, {
        recordId: '$recordId',
        fields: [TOTAL_VISITS_FIELD, VISITS_COMPLETED_FIELD, NAME_FIELD, PLAN_DATE_FIELD],
        optionalFields: [ASSIGNED_TO_NAME_FIELD]
    })
    wiredPlan({ data }) {
        if (!data) {
            return;
        }
        this.plan = data;
        const counts = `${data.fields.Total_Visits__c.value}|${data.fields.Visits_Completed__c.value}`;
        if (this.lastTotalVisits !== undefined && counts !== this.lastTotalVisits && this.wiredVisitsResult) {
            refreshApex(this.wiredVisitsResult);
        }
        this.lastTotalVisits = counts;
    }

    /** Set by c-day-plan-detail-tabs: the sub-tab label already says "Today's Visits (n)". */
    @api hideHeader = false;

    isCollapsed = false;
    plan;

    /** Plan date is before today (user's time zone): visits can no longer be added. */
    get isPastPlan() {
        const planDate = this.plan ? getFieldValue(this.plan, PLAN_DATE_FIELD) : null;
        if (!planDate) {
            return false;
        }
        const today = new Intl.DateTimeFormat('en-CA', { timeZone: TIME_ZONE }).format(new Date());
        return planDate < today;
    }

    get addVisitsDisabled() {
        return !this.plan || this.isPastPlan;
    }

    get addVisitsTitle() {
        return this.isPastPlan ? 'Visits cannot be added to a past plan.' : 'Add Accounts or Leads to this plan';
    }

    async openAddVisits() {
        const name = getFieldValue(this.plan, NAME_FIELD);
        const planDate = getFieldValue(this.plan, PLAN_DATE_FIELD);
        const assignedTo = getFieldValue(this.plan, ASSIGNED_TO_NAME_FIELD);
        const dateLabel = planDate
            ? new Intl.DateTimeFormat(undefined, { dateStyle: 'medium', timeZone: 'UTC' }).format(new Date(planDate))
            : null;
        const added = await DayPlanAddVisits.open({
            size: 'small',
            label: 'Add Visits',
            description: 'Select Accounts and Leads to add to this day plan',
            planId: this.recordId,
            subtitle: [name, dateLabel, assignedTo].filter(Boolean).join(' · ')
        });
        if (!added) {
            return;
        }
        // Table, highlights panel (Total Visits) and the map all reload.
        await refreshApex(this.wiredVisitsResult);
        notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        this.dispatchEvent(
            new ShowToastEvent({
                title: `${added} visit${added === 1 ? '' : 's'} added to the plan`,
                variant: 'success'
            })
        );
    }

    get sectionClass() {
        return this.isCollapsed ? 'slds-section' : 'slds-section slds-is-open';
    }

    get expandedText() {
        return String(!this.isCollapsed);
    }

    toggleSection() {
        this.isCollapsed = !this.isCollapsed;
    }

    get visitCount() {
        return this.visits.length;
    }

    get hasVisits() {
        return this.visits.length > 0;
    }

    get rows() {
        return this.visits.map((visit) => ({
            ...visit,
            statusLabel: (STATUSES[visit.status] || STATUSES.Planned).label,
            statusClass: (STATUSES[visit.status] || STATUSES.Planned).className,
            statusTitle: (STATUSES[visit.status] || STATUSES.Planned).title,
            icon: ICONS[visit.objectApiName],
            recordUrl: `/lightning/r/${visit.objectApiName}/${visit.recordId}/view`,
            addressLabel: visit.address || 'Open map',
            rowClass: 'visit-row',
            canRemove: this.canRemoveVisits && visit.status === 'Planned',
            removeTitle: `Remove ${visit.name} from the plan`
        }));
    }

    /** ✕ is shown for Pending visits only, and never on a past plan or the plan's last visit. */
    get canRemoveVisits() {
        return Boolean(this.plan) && !this.isPastPlan && this.visits.length > 1;
    }

    async handleRemoveClick(event) {
        const visit = this.visits.find((row) => row.visitId === event.currentTarget.dataset.id);
        if (!visit) {
            return;
        }
        const removed = await DayPlanRemoveVisit.open({
            size: 'small',
            label: 'Remove Visit',
            description: `Remove ${visit.name} from this day plan`,
            visitId: visit.visitId,
            name: visit.name,
            objectApiName: visit.objectApiName,
            address: visit.address
        });
        if (!removed) {
            return;
        }
        // Table, sub-tab count, highlights panel (Total Visits) and the map all reload.
        await refreshApex(this.wiredVisitsResult);
        notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        this.dispatchEvent(
            new ShowToastEvent({
                title: `${visit.name} removed from the plan`,
                variant: 'success'
            })
        );
    }

    handleNameClick(event) {
        event.preventDefault();
        event.stopPropagation();
        const { id, object } = event.currentTarget.dataset;
        this[NavigationMixin.Navigate]({
            type: 'standard__recordPage',
            attributes: { recordId: id, objectApiName: object, actionName: 'view' }
        });
    }
}