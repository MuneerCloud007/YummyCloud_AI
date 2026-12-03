import { LightningElement, api, wire } from 'lwc';
import getPlanVisits from '@salesforce/apex/DayPlanController.getPlanVisits';
import getPlanCheckIns from '@salesforce/apex/DayPlanController.getPlanCheckIns';

/**
 * "Visits & Check-Ins" section of the Day Plan Details tab (collapsible, like System
 * Information), holding the sub-tabs:
 * "Today's Visits (n)" (c-day-plan-visits) and "Today Check-Ins (n)" (c-day-plan-check-ins).
 * The counts come from the same cached Apex calls the tabs use, so adding a visit or
 * refreshing check-ins updates them too. The page's one map is c-day-plan-map on the right.
 */
export default class DayPlanDetailTabs extends LightningElement {
    @api recordId;

    visitCount;
    checkInCount;
    isCollapsed = false;

    get sectionClass() {
        return this.isCollapsed ? 'slds-section' : 'slds-section slds-is-open';
    }

    get expandedText() {
        return String(!this.isCollapsed);
    }

    toggleSection() {
        this.isCollapsed = !this.isCollapsed;
    }

    @wire(getPlanVisits, { planId: '$recordId' })
    wiredVisits({ data }) {
        if (data) {
            this.visitCount = data.length;
        }
    }

    @wire(getPlanCheckIns, { planId: '$recordId' })
    wiredCheckIns({ data }) {
        if (data) {
            this.checkInCount = data.length;
        }
    }

    get visitsLabel() {
        return this.visitCount === undefined ? "Today's Visits" : `Today's Visits (${this.visitCount})`;
    }

    get checkInsLabel() {
        return this.checkInCount === undefined ? 'Today Check-Ins' : `Today Check-Ins (${this.checkInCount})`;
    }
}