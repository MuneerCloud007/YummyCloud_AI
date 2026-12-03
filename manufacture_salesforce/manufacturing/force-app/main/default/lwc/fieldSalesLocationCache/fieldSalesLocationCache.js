import { LightningElement } from "lwc";
import {
  formatMeters,
  retryLocationCache,
  startLocationCache
} from "c/fieldSalesLocation";

export default class FieldSalesLocationCache extends LightningElement {
  state = "locating";
  position;
  errorMessage;
  stopCache;

  connectedCallback() {
    this.stopCache = startLocationCache((status) => {
      this.state = status.state;
      this.position = status.position;
      this.errorMessage = status.errorMessage;
    });
  }

  disconnectedCallback() {
    if (this.stopCache) {
      this.stopCache();
    }
  }

  get hasPosition() {
    return !!this.position;
  }

  get isWorking() {
    return (
      this.state === "locating" ||
      this.state === "refreshing" ||
      this.state === "retrying"
    );
  }

  get statusLabel() {
    switch (this.state) {
      case "ready":
        return "Location cache is ready";
      case "refreshing":
        return "Refreshing location in the background";
      case "retrying":
        return "Location refresh failed; retrying automatically";
      case "blocked":
        return "Location access needs attention";
      case "paused":
        return "Location refresh is paused while Salesforce is hidden";
      default:
        return "Getting your location";
    }
  }

  get accuracyLabel() {
    return this.position && this.position.accuracy != null
      ? `±${formatMeters(this.position.accuracy)}`
      : "";
  }

  get capturedAt() {
    return this.position ? this.position.capturedAt : null;
  }

  handleRetry() {
    this.state = "locating";
    this.errorMessage = undefined;
    retryLocationCache();
  }
}