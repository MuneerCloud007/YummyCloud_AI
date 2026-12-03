import { api } from "lwc";
import LightningModal from "lightning/modal";

/**
 * Opens the same check-in flow as the Lead header actions (c-lead-check-in-travel)
 * in a modal. Used on phones, where the header cannot show the changing button.
 */
export default class LeadCheckInModal extends LightningModal {
  @api recordId;
  @api objectApiName = "Lead";
  /** Check In or Check Out. */
  @api action;

  handleTravelClose(event) {
    this.close(event.detail);
  }
}