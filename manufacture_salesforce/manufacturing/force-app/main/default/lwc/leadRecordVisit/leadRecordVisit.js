import { LightningElement, api, wire } from 'lwc';
import { getRecord, getFieldValue, notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import CHECK_IN_ACTION from '@salesforce/schema/Lead.Check_In_Action__c';
import STREET from '@salesforce/schema/Lead.Street';
import CITY from '@salesforce/schema/Lead.City';
import STATE from '@salesforce/schema/Lead.State';
import POSTAL_CODE from '@salesforce/schema/Lead.PostalCode';
import COUNTRY from '@salesforce/schema/Lead.Country';
import LATITUDE from '@salesforce/schema/Lead.Latitude';
import LONGITUDE from '@salesforce/schema/Lead.Longitude';
import GEOCODE_STATUS from '@salesforce/schema/Lead.Geocode_Status__c';
import getRecordVisitContext from '@salesforce/apex/LeadCheckInController.getRecordVisitContext';
import FORM_FACTOR from '@salesforce/client/formFactor';
import LeadCheckInModal from 'c/leadCheckInModal';
import { formatDistance } from 'c/fieldSalesLeafletMap';

const IN_PROGRESS = 'In Progress';
const GEOCODE_PENDING = 'Pending';

/**
 * Fields whose change means the card must reload: the travel button state, the
 * address, and the result of the background map lookup. Edits to other fields
 * (Phone, Status, ...) are ignored. Optional, so a missing field permission
 * never breaks the card.
 */
const WATCHED_FIELDS = [CHECK_IN_ACTION, STREET, CITY, STATE, POSTAL_CODE, COUNTRY, LATITUDE, LONGITUDE, GEOCODE_STATUS];

/**
 * While the lead's address is being located (Geocode Status = Pending), the card
 * asks Salesforce to refresh the lead after these pauses (seconds); after the last
 * one it keeps 15 s gaps until the time limit. The background lookup usually takes
 * 5-30 s; a passing failure is retried by the server a minute later, hence the limit.
 */
const CHECK_DELAYS_S = [3, 5, 10, 15];
const CHECK_LIMIT_MS = 4 * 60 * 1000;
const TIMED_OUT_MESSAGE = 'Still locating this address on the map. Refresh the page to check again.';

/**
 * The phone button for each value of Lead.Check_In_Action__c (the viewing user's
 * next step). Busy = checked in at another lead; it opens the Check In flow, which
 * explains that the other visit must be closed first.
 */
const PHONE_BUTTONS = {
    'Check In': { label: 'Check In', action: 'Check In', variant: 'brand', icon: 'utility:checkin' },
    'Check Out': { label: 'Check Out', action: 'Check Out', variant: 'destructive', icon: 'utility:logout' },
    Busy: { label: 'Check In (Disabled)', action: 'Check In', variant: 'neutral', icon: 'utility:lock' }
};

/**
 * "Today's Activity" on every Lead page: the salesperson's whole day across all
 * leads (visits, distance = sum of each visit's Check In -> Check Out distance,
 * travel expense), today's route visit by visit, and the current visit. On
 * desktop, Check In / Check Out are Lead header actions; on phones the header
 * cannot show the changing action, so the same single button is shown here and
 * opens the same flow in a modal.
 */
export default class LeadRecordVisit extends LightningElement {
    @api recordId;

    context;
    visit;
    summary = { visitsToday: 0, distanceKm: 0, expense: 0, visits: [] };
    errorMessage;
    busyText;
    checkInAction;

    /** Values of WATCHED_FIELDS last seen; a different value means "reload". */
    lastFingerprint;
    /** Address-locating checks (see CHECK_DELAYS_S). */
    checkTimer;
    checkCount = 0;
    checkStartedAt;
    checkTimedOut = false;
    checkPaused = false;
    visibilityHandler;

    connectedCallback() {
        this.loadContext();
        // The button depends on the user's state, which may have changed on another lead
        // since this one was last viewed; refresh this lead's cached formula value.
        if (this.recordId) {
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        }
        // Checks pause while the browser tab is hidden and resume when it is shown again.
        this.visibilityHandler = () => this.handleVisibilityChange();
        document.addEventListener('visibilitychange', this.visibilityHandler);
    }

    disconnectedCallback() {
        // The user left the page: nothing keeps running in the background.
        this.stopChecking();
        if (this.visibilityHandler) {
            document.removeEventListener('visibilitychange', this.visibilityHandler);
        }
    }

    /**
     * Salesforce calls this whenever this lead's cached data changes: after Check In /
     * Check Out, after the user saves an address change, and after each locating check.
     * Reloads only when a watched value really changed.
     */
    @wire(getRecord, { recordId: '$recordId', optionalFields: WATCHED_FIELDS })
    wiredLead({ data }) {
        if (!data) {
            return;
        }
        this.checkInAction = getFieldValue(data, CHECK_IN_ACTION);
        const fingerprint = WATCHED_FIELDS.map((field) => normalize(getFieldValue(data, field))).join('|');
        const changed = this.lastFingerprint !== undefined && fingerprint !== this.lastFingerprint;
        this.lastFingerprint = fingerprint;
        if (changed) {
            // A changed address starts a fresh round of checks.
            this.resetChecks();
            this.loadContext({ quiet: true });
        }
    }

    // ------------------------------------------------------------ Address-locating checks

    get isLocating() {
        return !!this.context && this.context.geocodeStatus === GEOCODE_PENDING && !this.context.addressProblem;
    }

    /** After every load: keep checking while the address is being located, otherwise stop. */
    updateChecking() {
        if (this.isLocating && !this.checkTimedOut) {
            this.scheduleCheck();
        } else {
            this.stopChecking();
        }
    }

    scheduleCheck() {
        if (this.checkTimer || this.checkPaused) {
            return;
        }
        if (!this.checkStartedAt) {
            this.checkStartedAt = Date.now();
        }
        if (Date.now() - this.checkStartedAt > CHECK_LIMIT_MS) {
            this.checkTimedOut = true;
            this.stopChecking();
            return;
        }
        if (document.hidden) {
            this.checkPaused = true;
            return;
        }
        const delayS = CHECK_DELAYS_S[Math.min(this.checkCount, CHECK_DELAYS_S.length - 1)];
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.checkTimer = setTimeout(() => this.runCheck(), delayS * 1000);
    }

    /** Asks Salesforce for this lead's latest values; wiredLead reloads the card if the lookup finished. */
    async runCheck() {
        this.checkTimer = undefined;
        this.checkCount++;
        try {
            await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        } catch (error) {
            // A failed refresh is retried at the next check.
        }
        // No change yet (still Pending): wiredLead does not fire, so schedule the next check here.
        if (this.isLocating) {
            this.scheduleCheck();
        }
    }

    handleVisibilityChange() {
        if (document.hidden) {
            if (this.checkTimer) {
                clearTimeout(this.checkTimer);
                this.checkTimer = undefined;
                this.checkPaused = true;
            }
        } else if (this.checkPaused) {
            this.checkPaused = false;
            // Check straight away: the lookup may have finished while the tab was hidden.
            this.runCheck();
        }
    }

    stopChecking() {
        if (this.checkTimer) {
            clearTimeout(this.checkTimer);
        }
        this.checkTimer = undefined;
        this.checkPaused = false;
    }

    resetChecks() {
        this.stopChecking();
        this.checkCount = 0;
        this.checkStartedAt = undefined;
        this.checkTimedOut = false;
    }

    // ------------------------------------------------------------ Getters

    get isBusy() {
        return !!this.busyText;
    }

    /** Phone only; desktop keeps the button in the page header. */
    get phoneButton() {
        if (FORM_FACTOR !== 'Small' || !this.checkInAction || (this.context && this.context.isConverted)) {
            return null;
        }
        return PHONE_BUTTONS[this.checkInAction] || null;
    }

    get cardTitle() {
        return "Today's Activity";
    }

    get hasRoute() {
        return !!this.summary && !!this.summary.visits && this.summary.visits.length > 0;
    }

    /** Today's visits at every lead, in order, with this lead's rows marked. */
    get routeRows() {
        return (this.summary.visits || []).map((v) => {
            const isThisLead = v.leadId === this.recordId;
            const inProgress = !v.checkOutTime;
            return {
                ...v,
                isThisLead,
                leadUrl: v.leadId ? `/lightning/r/Lead/${v.leadId}/view` : null,
                visitUrl: `/lightning/r/Check_In__c/${v.checkInId}/view`,
                timeLabel: `${formatTime(v.checkInTime)} → ${inProgress ? 'In progress' : formatTime(v.checkOutTime)}`,
                kmLabel: `${Number(v.distanceKm || 0).toFixed(2)} km`,
                amountLabel: `₹${Number(v.expense || 0).toFixed(2)}`,
                rowClass: `route-row${isThisLead ? ' route-row_this' : ''}${inProgress ? ' route-row_open' : ''}`
            };
        });
    }

    get isAddressNotFound() {
        return !!this.context && !this.context.hasLocation && this.context.geocodeStatus === 'Not Found';
    }

    /** Yellow warning: no City or Street (Check In blocked), or the address was not found on the map (Check In allowed). */
    get showNoLocation() {
        return !!this.context && !this.context.isConverted && (!!this.context.addressProblem || this.isAddressNotFound);
    }

    get noLocationMessage() {
        if (!this.context) {
            return '';
        }
        return this.context.addressProblem || this.context.mapMessage;
    }

    /** Blue note, information only: the address is still being located, the lookup failed, or the location is approximate. */
    get locationNote() {
        if (!this.context || this.context.isConverted || this.context.addressProblem || this.isAddressNotFound) {
            return null;
        }
        if (!this.context.hasLocation) {
            return this.isLocating && this.checkTimedOut ? TIMED_OUT_MESSAGE : this.context.mapMessage;
        }
        return this.context.locationLabel
            ? `Lead location: ${this.context.locationLabel} (approximate). Add the full address for an exact location.`
            : null;
    }

    get isVisitElsewhere() {
        return !!this.visit && this.visit.leadId !== this.recordId;
    }

    get statusBadgeClass() {
        return 'status-badge status-in-progress';
    }

    get fromLeadLabel() {
        if (!this.visit) {
            return '';
        }
        if (this.visit.distanceFromLeadM != null) {
            return formatDistance(this.visit.distanceFromLeadM);
        }
        if (this.visit.leadLocationLevel === 'none') {
            return 'Not on map';
        }
        return this.visit.leadLocationLevel && this.visit.leadLocationLevel !== 'exact'
            ? `Approximate (${this.visit.leadLocationLevel} level)`
            : '—';
    }

    get checkInPlace() {
        if (!this.visit) {
            return '';
        }
        if (this.visit.checkInAddress) {
            return this.visit.checkInAddress;
        }
        return this.visit.checkInLatitude != null
            ? `${Number(this.visit.checkInLatitude).toFixed(5)}, ${Number(this.visit.checkInLongitude).toFixed(5)}`
            : '';
    }

    // ------------------------------------------------------------ Data

    /** quiet: background reloads (address changed, locating checks) keep the card visible without a spinner. */
    async loadContext({ quiet = false } = {}) {
        if (!quiet) {
            this.busyText = 'Loading';
        }
        this.errorMessage = undefined;
        try {
            const context = await getRecordVisitContext({ leadId: this.recordId });
            this.context = context;
            // Only an open visit is shown; once checked out the section (and its badge) disappears.
            const current = context.currentVisit;
            this.visit = current && current.status === IN_PROGRESS ? current : undefined;
            this.summary = context.summary;
        } catch (error) {
            this.errorMessage = reduceError(error);
        } finally {
            this.busyText = undefined;
        }
        this.updateChecking();
    }

    // ------------------------------------------------------------ Handlers

    /** Phone button: the same flow as the desktop header actions. */
    async handlePhoneButton() {
        const button = this.phoneButton;
        if (!button || this.isBusy) {
            return;
        }
        const result = await LeadCheckInModal.open({
            size: 'small',
            label: button.label,
            recordId: this.recordId,
            action: button.action
        });
        if (result && result.changed) {
            this.loadContext();
        }
    }
}

function reduceError(error) {
    if (error && error.body && error.body.message) {
        return error.body.message;
    }
    if (error && error.message) {
        return error.message;
    }
    return 'Something went wrong. Please try again.';
}

/** Same value whatever the spacing or letter case, so "bardhaman " and "Bardhaman" do not count as a change. */
function normalize(value) {
    return value == null ? '' : String(value).replace(/\s+/g, ' ').trim().toLowerCase();
}

function formatTime(value) {
    return value ? new Date(value).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : '';
}