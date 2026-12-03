import { LightningElement, api, wire } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import { notifyRecordUpdateAvailable } from "lightning/uiRecordApi";
import { MessageContext, publish } from "lightning/messageService";
import VISIT_UPDATE_CHANNEL from "@salesforce/messageChannel/VisitUpdate__c";
import USER_ID from "@salesforce/user/Id";
import getTravelState from "@salesforce/apex/LeadCheckInController.getTravelState";
import checkIn from "@salesforce/apex/LeadCheckInController.checkInWithCapturedAt";
import checkOutCurrentVisit from "@salesforce/apex/LeadCheckInController.checkOutCurrentVisitWithCapturedAt";
import getPlaceName from "@salesforce/apex/LeadCheckInController.getPlaceName";
import getAccountTravelState from "@salesforce/apex/AccountCheckInController.getTravelState";
import checkInAccount from "@salesforce/apex/AccountCheckInController.checkInWithCapturedAt";
import checkOutAccount from "@salesforce/apex/AccountCheckInController.checkOutCurrentVisitWithCapturedAt";
import {
  getPositionForAction,
  formatMeters,
  MAX_ACCURACY_M
} from "c/fieldSalesLocation";
import { formatDistance } from "c/fieldSalesLeafletMap";

export const ACTION_CHECK_IN = "Check In";
export const ACTION_CHECK_OUT = "Check Out";

const STEP = {
  LOADING: "loading",
  WRONG_STEP: "wrongStep",
  CONVERTED: "converted",
  NO_ADDRESS: "noAddress",
  NOT_FOUND: "notFound",
  LOCATING: "locating",
  NOTES: "notes",
  SAVING: "saving",
  DONE: "done",
  ERROR: "error"
};

/**
 * Body of the Check In / Check Out quick actions on Lead (and of the phone modal).
 * The wrapper sets `action`; this component checks it is the user's correct next
 * step, captures the device location and calls Apex.
 * Fires `close` (detail.changed = true when a record was saved).
 */
export default class LeadCheckInTravel extends LightningElement {
  step = STEP.LOADING;
  state;
  result;
  position;
  capturedAt;
  placeName;
  notes = "";
  accuracyText;
  errorMessage;
  saved = false;
  _recordId;
  _action;
  _objectApiName = "Lead";
  _loadScheduled = false;
  _loadedInputKey;
  /** Set when the user cancels or closes the window: a GPS answer arriving later must not save a visit. */
  _cancelled = false;

  @wire(MessageContext)
  messageContext;

  @api
  get recordId() {
    return this._recordId;
  }
  set recordId(value) {
    this._recordId = value;
    this.scheduleInitialLoad();
  }

  @api
  get action() {
    return this._action;
  }
  set action(value) {
    this._action = value;
    this.scheduleInitialLoad();
  }

  @api
  get objectApiName() {
    return this._objectApiName;
  }
  set objectApiName(value) {
    this._objectApiName = value || "Lead";
    this.scheduleInitialLoad();
  }

  /**
   * Public properties can arrive in any order, especially inside LightningModal.
   * Wait for both the record and action so Check Out cannot briefly start as Check In.
   */
  scheduleInitialLoad() {
    if (
      this._loadScheduled ||
      !this._recordId ||
      ![ACTION_CHECK_IN, ACTION_CHECK_OUT].includes(this._action)
    ) {
      return;
    }
    this._loadScheduled = true;
    Promise.resolve().then(() => {
      this._loadScheduled = false;
      const inputKey = `${this._objectApiName}:${this._recordId}:${this._action}`;
      if (inputKey === this._loadedInputKey) {
        return;
      }
      this._loadedInputKey = inputKey;
      this.load();
    });
  }

  disconnectedCallback() {
    // Quick action / modal closed with X or Esc while still locating.
    this._cancelled = true;
  }

  // ------------------------------------------------------------ View state

  get header() {
    return this.isCheckOut ? "Check Out" : "Check In";
  }

  get isCheckOut() {
    return this.action === ACTION_CHECK_OUT;
  }

  get isLoading() {
    return this.step === STEP.LOADING;
  }
  get isWrongStep() {
    return this.step === STEP.WRONG_STEP;
  }
  get isConverted() {
    return this.step === STEP.CONVERTED;
  }
  get isNoAddress() {
    return this.step === STEP.NO_ADDRESS;
  }
  get isNotFound() {
    return this.step === STEP.NOT_FOUND;
  }

  /** "This lead's address (…) was not found on the map. …" from the server. */
  get notFoundMessage() {
    return this.state && this.state.mapMessage
      ? this.state.mapMessage
      : "This lead's address was not found on the map.";
  }
  get isLocating() {
    return this.step === STEP.LOCATING;
  }
  get isNotes() {
    return this.step === STEP.NOTES;
  }
  get isSaving() {
    return this.step === STEP.SAVING;
  }
  get isDone() {
    return this.step === STEP.DONE;
  }
  get isError() {
    return this.step === STEP.ERROR;
  }
  get isBusy() {
    return this.isLoading || this.isLocating || this.isSaving;
  }
  get isInfoOnly() {
    return (
      this.isWrongStep ||
      this.isConverted ||
      this.isNoAddress ||
      this.isNotFound
    );
  }

  get locatingText() {
    return this.accuracyText
      ? `Getting your location… ${this.accuracyText}`
      : "Getting your location…";
  }

  get savingText() {
    return this.isCheckOut ? "Checking out…" : "Checking in…";
  }

  get wrongStepMessage() {
    if (!this.state) {
      return "";
    }
    if (this.state.nextAction === ACTION_CHECK_OUT) {
      return `You are checked in at ${this.state.openVisit.leadName}. Check Out of that visit first.`;
    }
    return "You have no open visit. Use Check In at this lead.";
  }

  /** Link to the lead of the open visit when it is a different lead. */
  get openVisitUrl() {
    const visit = this.state && this.state.openVisit;
    return visit && visit.leadId !== this._recordId
      ? `/lightning/r/Lead/${visit.leadId}/view`
      : null;
  }

  get leadName() {
    return this.state ? this.state.leadName : "";
  }

  get addressProblem() {
    return this.state && this.state.addressProblem
      ? this.state.addressProblem
      : "Add the lead's City (or Street) before checking in.";
  }

  get openVisitName() {
    return this.state && this.state.openVisit
      ? this.state.openVisit.leadName
      : "";
  }

  /** Location just captured on this device. */
  get capturedPlace() {
    return describePlace(
      this.placeName,
      this.position && this.position.latitude,
      this.position && this.position.longitude
    );
  }

  get capturedAccuracy() {
    if (!this.position || this.position.accuracy == null) {
      return "";
    }
    const lowAccuracy =
      this.position.accuracy > MAX_ACCURACY_M ? " · low accuracy" : "";
    return `±${formatMeters(this.position.accuracy)}${lowAccuracy}`;
  }

  /** Start of the open visit, shown when checking out. */
  get startTime() {
    return this.state && this.state.openVisit
      ? this.state.openVisit.checkInTime
      : null;
  }

  get startPlace() {
    const visit = this.state && this.state.openVisit;
    return visit
      ? describePlace(
          visit.checkInAddress,
          visit.checkInLatitude,
          visit.checkInLongitude
        )
      : "";
  }

  get resultTitle() {
    return this.result ? `Checked in at ${this.result.leadName}` : "";
  }

  get resultTime() {
    return this.result ? this.result.checkInTime : this.capturedAt;
  }

  get resultFromLead() {
    if (!this.result) {
      return "";
    }
    if (this.result.distanceFromLeadM != null) {
      return `${formatDistance(this.result.distanceFromLeadM)} from the lead address`;
    }
    if (this.result.leadLocationLevel === "none") {
      return this.state && this.state.geocodeStatus === "Not Found"
        ? "Lead address was not found on the map; distance from the lead is not shown"
        : "Lead address is not on the map yet; distance from the lead is not shown";
    }
    const label = this.state && this.state.locationLabel;
    return label ? `Lead location is approximate (${label})` : "";
  }

  get submitDisabled() {
    return !this.position || this.isBusy;
  }

  // ------------------------------------------------------------ Flow

  async load() {
    this._cancelled = false;
    this.step = STEP.LOADING;
    this.errorMessage = undefined;
    this.state = undefined;
    this.position = undefined;
    this.capturedAt = undefined;
    this.placeName = undefined;

    if (this.isCheckOut) {
      await this.loadCheckOut();
      return;
    }

    // Check In no longer waits for getTravelState. The save method already
    // validates the address, conversion state and cross-object open visit.
    if ((await this.capturePosition()) && !this._cancelled) {
      await this.saveCheckIn();
    }
  }

  /**
   * Check Out shows the notes as soon as the cache is read. Visit context is
   * fetched in parallel and fills the heading/details when it arrives.
   */
  async loadCheckOut() {
    const statePromise = this.fetchTravelState();
    const hasPosition = await this.capturePosition();
    if (this._cancelled) {
      return;
    }
    if (hasPosition) {
      this.step = STEP.NOTES;
      this.lookupPlaceName();
    }

    const state = await statePromise;
    if (!state || !hasPosition || this.saved || this.isSaving) {
      return;
    }
    if (state.nextAction !== this.action) {
      this.step = STEP.WRONG_STEP;
    }
  }

  async fetchTravelState() {
    try {
      this.state =
        this.objectApiName === "Account"
          ? await getAccountTravelState({ accountId: this._recordId })
          : await getTravelState({ leadId: this._recordId });
      return this.state;
    } catch (error) {
      // If the user already pressed Done, let the save request provide the
      // authoritative result instead of replacing its saving state.
      if (!this.saved && !this.isSaving) {
        this.fail(error);
      }
      return undefined;
    }
  }

  async capturePosition() {
    this.step = STEP.LOCATING;
    this.accuracyText = undefined;
    try {
      this.position = await getPositionForAction(
        (reading) => {
          if (reading.accuracy != null) {
            this.accuracyText = `±${formatMeters(reading.accuracy)}`;
          }
        },
        { allowLowAccuracy: this.isCheckOut }
      );
      // The time shown on screen is when the user acts. The position may come
      // from the background cache, so its own GPS timestamp can be minutes old
      // (even earlier than the check-in); that timestamp is still sent to Apex
      // as locationCapturedAt.
      this.capturedAt = new Date().toISOString();
      return true;
    } catch (error) {
      this.fail(error);
      return false;
    }
  }

  async lookupPlaceName() {
    this.placeName = undefined;
    const { latitude, longitude } = this.position;
    try {
      const name = await getPlaceName({ latitude, longitude });
      // Ignore a late answer for an earlier capture.
      if (
        this.position &&
        this.position.latitude === latitude &&
        this.position.longitude === longitude
      ) {
        this.placeName = name;
      }
    } catch (error) {
      // The coordinates are shown instead; the visit record gets its place name later.
    }
  }

  async saveCheckIn() {
    this.step = STEP.SAVING;
    try {
      this.result = await (
        this.objectApiName === "Account" ? checkInAccount : checkIn
      )({
        ...(this.objectApiName === "Account"
          ? { accountId: this._recordId }
          : { leadId: this._recordId }),
        deviceLatitude: this.position.latitude,
        deviceLongitude: this.position.longitude,
        deviceAccuracy: this.position.accuracy,
        locationCapturedAt: this.position.capturedAt,
        locationSource: this.position.source
      });
      this.saved = true;
      this.step = STEP.DONE;
      this.lookupPlaceName();
      this.refreshRecords(this.result);
    } catch (error) {
      this.fail(error);
    }
  }

  /** Done: check out, saving the travel note when one was written (it is optional). */
  handleDoneCheckOut() {
    this.checkOut(this.notes);
  }

  async checkOut(notes) {
    if (this.submitDisabled) {
      return;
    }
    this.step = STEP.SAVING;
    try {
      const response = await (
        this.objectApiName === "Account"
          ? checkOutAccount
          : checkOutCurrentVisit
      )({
        deviceLatitude: this.position.latitude,
        deviceLongitude: this.position.longitude,
        deviceAccuracy: this.position.accuracy,
        locationCapturedAt: this.position.capturedAt,
        locationSource: this.position.source,
        notes
      });
      this.saved = true;
      this.toast(
        "Visit completed",
        `Visit at ${response.leadName} completed.`,
        "success"
      );
      this.refreshRecords(response);
      this.close();
    } catch (error) {
      this.fail(error);
    }
  }

  handleRetry() {
    this.load();
  }

  handleNotesChange(event) {
    this.notes = event.target.value;
  }

  handleCancel() {
    // Closing before a visit is saved changes nothing (a GPS answer still on its way is ignored).
    this._cancelled = true;
    this.close();
  }

  handleDone() {
    this.close();
  }

  // ------------------------------------------------------------ Helpers

  close() {
    if (this.isWrongStep) {
      // Opening the wrong step re-synced the user's check-in state; refresh the header button.
      this.refreshRecords();
    }
    this.dispatchEvent(
      new CustomEvent("close", { detail: { changed: this.saved } })
    );
  }

  /**
   * Tells open screens which records changed: the user (header button), this lead,
   * the lead of the visit and the visit itself, so every card and map refreshes.
   */
  refreshRecords(saved) {
    const ids = [USER_ID, this._recordId];
    if (saved) {
      ids.push(saved.checkInId, saved.leadId);
    }
    if (this.state && this.state.openVisit) {
      ids.push(this.state.openVisit.leadId);
    }
    notifyRecordUpdateAvailable(
      [...new Set(ids.filter((id) => !!id))].map((recordId) => ({ recordId }))
    );
    publish(this.messageContext, VISIT_UPDATE_CHANNEL, {
      recordId: this._recordId,
      objectApiName: this.objectApiName
    });
  }

  fail(error) {
    this.errorMessage = reduceError(error);
    this.step = STEP.ERROR;
  }

  toast(title, message, variant) {
    this.dispatchEvent(
      new ShowToastEvent({ title, message, variant, mode: "pester" })
    );
  }
}

function describePlace(name, latitude, longitude) {
  if (name) {
    return name;
  }
  if (latitude == null || longitude == null) {
    return "";
  }
  return `${Number(latitude).toFixed(5)}, ${Number(longitude).toFixed(5)}`;
}

function reduceError(error) {
  if (error && error.body && error.body.message) {
    return error.body.message;
  }
  if (error && error.message) {
    return error.message;
  }
  return "Something went wrong. Please try again.";
}