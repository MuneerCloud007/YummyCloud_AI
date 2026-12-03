import { LightningElement, api, wire } from "lwc";
import {
  getRecord,
  getFieldValue,
  notifyRecordUpdateAvailable
} from "lightning/uiRecordApi";
import {
  APPLICATION_SCOPE,
  MessageContext,
  subscribe,
  unsubscribe
} from "lightning/messageService";
import FORM_FACTOR from "@salesforce/client/formFactor";
import VISIT_UPDATE_CHANNEL from "@salesforce/messageChannel/VisitUpdate__c";
import getLeadCheckIns from "@salesforce/apex/LeadCheckInController.getMyCheckIns";
import getAccountCheckIns from "@salesforce/apex/AccountCheckInController.getMyCheckIns";
import LEAD_STREET from "@salesforce/schema/Lead.Street";
import LEAD_CITY from "@salesforce/schema/Lead.City";
import LEAD_STATE from "@salesforce/schema/Lead.State";
import LEAD_POSTAL_CODE from "@salesforce/schema/Lead.PostalCode";
import LEAD_COUNTRY from "@salesforce/schema/Lead.Country";
import BILLING_STREET from "@salesforce/schema/Account.BillingStreet";
import BILLING_CITY from "@salesforce/schema/Account.BillingCity";
import BILLING_STATE from "@salesforce/schema/Account.BillingState";
import BILLING_POSTAL_CODE from "@salesforce/schema/Account.BillingPostalCode";
import BILLING_COUNTRY from "@salesforce/schema/Account.BillingCountry";
import LEAD_CHECK_IN_ACTION from "@salesforce/schema/Lead.Check_In_Action__c";
import ACCOUNT_CHECK_IN_ACTION from "@salesforce/schema/Account.Check_In_Action__c";
import { startLocationCache } from "c/fieldSalesLocation";
import LeadCheckInModal from "c/leadCheckInModal";

const LEAD_ADDRESS_FIELDS = [
  LEAD_STREET,
  LEAD_CITY,
  LEAD_STATE,
  LEAD_POSTAL_CODE,
  LEAD_COUNTRY,
  LEAD_CHECK_IN_ACTION
];
const ACCOUNT_ADDRESS_FIELDS = [
  BILLING_STREET,
  BILLING_CITY,
  BILLING_STATE,
  BILLING_POSTAL_CODE,
  BILLING_COUNTRY,
  ACCOUNT_CHECK_IN_ACTION
];

const MOBILE_BUTTONS = {
  "Check In": {
    label: "Check In",
    action: "Check In",
    variant: "brand",
    icon: "utility:checkin",
    disabled: false
  },
  "Check Out": {
    label: "Check Out",
    action: "Check Out",
    variant: "destructive",
    icon: "utility:logout",
    disabled: false
  },
  Busy: {
    label: "Check In (Disabled)",
    action: "Check In",
    variant: "neutral",
    icon: "utility:lock",
    disabled: true
  }
};

/** A Salesforce Activity Timeline-style view of the viewing user's visits at a Lead or Account. */
export default class RecordVisitTimeline extends LightningElement {
  @api recordId;
  @api objectApiName = "Lead";

  rows = [];
  loaded = false;
  errorMessage;
  record;
  checkInAction;
  stopLocationCache;
  visitUpdateSubscription;
  loadSequence = 0;
  collapsedGroupKeys = [];

  @wire(MessageContext)
  messageContext;

  connectedCallback() {
    // The desktop utility bar starts this service globally. Salesforce
    // mobile has no utility bar, so this shared Lead/Account record-page
    // component keeps the same cache warm while the page is active.
    this.stopLocationCache = startLocationCache();
    this.subscribeToVisitUpdates();
    this.load();
  }

  disconnectedCallback() {
    if (this.stopLocationCache) {
      this.stopLocationCache();
      this.stopLocationCache = undefined;
    }
    if (this.visitUpdateSubscription) {
      unsubscribe(this.visitUpdateSubscription);
      this.visitUpdateSubscription = undefined;
    }
  }

  renderedCallback() {
    // MessageContext can be wired after connectedCallback on some mobile pages.
    this.subscribeToVisitUpdates();
  }

  get hasVisits() {
    return this.rows.length > 0;
  }

  @wire(getRecord, { recordId: "$recordId", fields: "$recordFields" })
  wiredRecord({ data }) {
    if (data) {
      this.record = data;
      this.checkInAction = getFieldValue(
        data,
        this.objectApiName === "Account"
          ? ACCOUNT_CHECK_IN_ACTION
          : LEAD_CHECK_IN_ACTION
      );
    }
  }

  get recordFields() {
    return this.objectApiName === "Account"
      ? ACCOUNT_ADDRESS_FIELDS
      : LEAD_ADDRESS_FIELDS;
  }

  get addressTitle() {
    return this.objectApiName === "Account" ? "Billing Address" : "Address";
  }

  get emptyAddressMessage() {
    return this.objectApiName === "Account"
      ? "No billing address entered."
      : "No address entered.";
  }

  get street() {
    return getFieldValue(
      this.record,
      this.objectApiName === "Account" ? BILLING_STREET : LEAD_STREET
    );
  }

  get city() {
    return getFieldValue(
      this.record,
      this.objectApiName === "Account" ? BILLING_CITY : LEAD_CITY
    );
  }

  get state() {
    return getFieldValue(
      this.record,
      this.objectApiName === "Account" ? BILLING_STATE : LEAD_STATE
    );
  }

  get postalCode() {
    return getFieldValue(
      this.record,
      this.objectApiName === "Account" ? BILLING_POSTAL_CODE : LEAD_POSTAL_CODE
    );
  }

  get country() {
    return getFieldValue(
      this.record,
      this.objectApiName === "Account" ? BILLING_COUNTRY : LEAD_COUNTRY
    );
  }

  get hasAddress() {
    return [
      this.street,
      this.city,
      this.state,
      this.postalCode,
      this.country
    ].some((value) => !!value);
  }

  get mobileButton() {
    return FORM_FACTOR === "Small" && this.checkInAction
      ? MOBILE_BUTTONS[this.checkInAction] || null
      : null;
  }

  get groups() {
    const grouped = new Map();
    this.rows.forEach((visit) => {
      const date = new Date(visit.checkInTime);
      const key = `${date.getFullYear()}-${date.getMonth()}`;
      if (!grouped.has(key)) {
        const isExpanded = !this.collapsedGroupKeys.includes(key);
        grouped.set(key, {
          key,
          label: new Intl.DateTimeFormat(undefined, {
            month: "long",
            year: "numeric"
          }).format(date),
          isExpanded,
          chevronIcon: isExpanded
            ? "utility:chevrondown"
            : "utility:chevronright",
          visits: []
        });
      }
      grouped.get(key).visits.push(visit);
    });
    return Array.from(grouped.values());
  }

  handleGroupToggle(event) {
    const groupKey = event.currentTarget.dataset.groupKey;
    if (!groupKey) {
      return;
    }

    this.collapsedGroupKeys = this.collapsedGroupKeys.includes(groupKey)
      ? this.collapsedGroupKeys.filter((key) => key !== groupKey)
      : [...this.collapsedGroupKeys, groupKey];
  }

  async load() {
    if (!this.recordId) {
      return;
    }
    const sequence = ++this.loadSequence;
    this.loaded = false;
    try {
      const records =
        this.objectApiName === "Account"
          ? await getAccountCheckIns({ accountId: this.recordId })
          : await getLeadCheckIns({ leadId: this.recordId });
      if (sequence !== this.loadSequence) {
        return;
      }
      this.rows = records.map((record, index) =>
        this.toTimelineVisit(record, index)
      );
      this.errorMessage = undefined;
    } catch (error) {
      if (sequence !== this.loadSequence) {
        return;
      }
      this.rows = [];
      this.errorMessage =
        error?.body?.message || "Unable to load visit history.";
    } finally {
      if (sequence === this.loadSequence) {
        this.loaded = true;
      }
    }
  }

  subscribeToVisitUpdates() {
    if (this.visitUpdateSubscription || !this.messageContext) {
      return;
    }
    this.visitUpdateSubscription = subscribe(
      this.messageContext,
      VISIT_UPDATE_CHANNEL,
      (message) => this.handleVisitUpdate(message),
      { scope: APPLICATION_SCOPE }
    );
  }

  handleVisitUpdate(message) {
    if (
      message?.recordId === this.recordId &&
      message?.objectApiName === this.objectApiName
    ) {
      this.load();
    }
  }

  async handleMobileAction() {
    const button = this.mobileButton;
    if (!button || button.disabled) {
      return;
    }
    const result = await LeadCheckInModal.open({
      size: "small",
      label: button.label,
      recordId: this.recordId,
      objectApiName: this.objectApiName,
      action: button.action
    });
    if (result && result.changed) {
      await notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
      await this.load();
    }
  }

  toTimelineVisit(record, index) {
    const open = !record.checkOutTime || record.status === "In Progress";
    return {
      ...record,
      id: record.id || `${record.name}-${index}`,
      recordUrl: `/lightning/r/Check_In__c/${record.id}/view`,
      iconName: open ? "utility:clock" : "utility:check",
      markerClass: `marker ${open ? "marker_open" : "marker_done"}`,
      lineClass: "line",
      statusClass: `status ${open ? "status_open" : "status_done"}`,
      statusLabel: open ? "In progress" : "Completed",
      checkInLabel: formatDateTime(record.checkInTime),
      checkOutLabel: open
        ? "Currently checked in"
        : `Checked out: ${formatDateTime(record.checkOutTime)}`
    };
  }
}

function formatDateTime(value) {
  return value
    ? new Intl.DateTimeFormat(undefined, {
        day: "numeric",
        month: "short",
        year: "numeric",
        hour: "numeric",
        minute: "2-digit"
      }).format(new Date(value))
    : "";
}