import { getLocationService } from "lightning/mobileCapabilities";
import USER_ID from "@salesforce/user/Id";

/**
 * Shared device-location service for field sales.
 *
 * The Akash Manufacturing utility-bar component keeps this module alive while
 * the Lightning app is open. The latest successful reading is cached in memory,
 * persisted for the current Salesforce user across browser tabs and refreshed
 * every 40 seconds. A cache older than 10 minutes is expired: it is refreshed
 * immediately, and Check In / Check Out wait for a fresh reading instead.
 */

// How long one GPS attempt may take (was 10 s; the permission popup and a
// "cold" GPS on the first request often need longer).
const WINDOW_MS = 20000;
// Check In / Check Out: how many GPS attempts before showing an error, and the
// pause between attempts. Permission errors are never retried.
const ACTION_ATTEMPTS = 3;
const ACTION_RETRY_PAUSE_MS = 2000;
const MOBILE_RETRY_MS = 1000;
const REFRESH_MS = 40000;
// A cached reading older than this is expired: Check In / Check Out wait for a
// fresh GPS reading instead, and the background cache refreshes at once.
const CACHE_MAX_AGE_MS = 10 * 60 * 1000;
const IMMEDIATE_REFRESH_AGE_MS = CACHE_MAX_AGE_MS;
// GPS times up to this far in the future are accepted (small clock differences).
const CLOCK_SKEW_MS = 60 * 1000;
const RETRY_DELAYS_MS = [10000, 20000, 40000];
const LOCAL_CACHE_KEY = `field-sales-location:${USER_ID}`;
const LEADER_KEY = `field-sales-location-leader:${USER_ID}`;
const LEADER_LEASE_MS = REFRESH_MS + WINDOW_MS + 10000;
const INSTANCE_ID = `${Date.now()}:${Math.random().toString(36).slice(2)}`;

export const TARGET_ACCURACY_M = 30;
export const MAX_ACCURACY_M = 100;
export const MAX_BROWSER_ACCURACY_M = 1000;
export const SOURCE_MOBILE = "Mobile GPS";
export const SOURCE_BROWSER = "Browser";

let cachedPosition;
let cacheHydrated = false;
let activePositionPromise;
let refreshTimer;
let cacheRunning = false;
let consumerCount = 0;
let retryAttempt = 0;
let visibilityHandler;
const statusListeners = new Set();
const progressListeners = new Set();

/** Starts the app-wide 40-second location cache. Returns a cleanup function. */
export function startLocationCache(onStatus) {
  hydrateCache();
  syncCacheFromStorage();
  consumerCount += 1;
  if (onStatus) {
    statusListeners.add(onStatus);
  }
  ensureCacheRuntime();
  if (consumerCount === 1) {
    if (!document.hidden) {
      scheduleNextRefresh();
    } else {
      notifyStatus("paused");
    }
  } else {
    notifyOne(onStatus, cachedPosition ? "ready" : "locating");
  }

  let stopped = false;
  return () => {
    if (stopped) {
      return;
    }
    stopped = true;
    if (onStatus) {
      statusListeners.delete(onStatus);
    }
    consumerCount = Math.max(0, consumerCount - 1);
    if (consumerCount === 0) {
      stopLocationCache();
    }
  };
}

/** Stops automatic refreshes. The latest reading remains in local storage. */
export function stopLocationCache() {
  cacheRunning = false;
  consumerCount = 0;
  clearRefreshTimer();
  releaseLeaderLease();
  if (visibilityHandler) {
    document.removeEventListener("visibilitychange", visibilityHandler);
    visibilityHandler = undefined;
  }
}

/** Manual retry used by the utility panel after permission or device errors. */
export function retryLocationCache() {
  hydrateCache();
  syncCacheFromStorage();
  retryAttempt = 0;
  ensureCacheRuntime();
  scheduleRefresh(0);
}

/** Returns a defensive copy of the current cache, with no time-based expiry. */
export function getCachedPosition() {
  hydrateCache();
  syncCacheFromStorage();
  return cachedPosition ? { ...cachedPosition } : undefined;
}

/**
 * Position for Check In / Check Out.
 *
 * A cached reading 10 minutes old or newer is returned immediately. If there is
 * no cache, or it has expired, this joins the GPS request already running in the
 * background (never a duplicate request) or starts one, retrying up to
 * ACTION_ATTEMPTS times when the reading is too slow or too rough (never on
 * permission errors).
 */
export async function getPositionForAction(
  onProgress,
  { strict = false, allowLowAccuracy = false } = {}
) {
  hydrateCache();
  syncCacheFromStorage();
  // Use the cache only while it is fresh (10 minutes or newer).
  if (cachedPosition && !isCacheExpired()) {
    return { ...cachedPosition, fromCache: true };
  }

  let lastError;
  for (let attempt = 1; attempt <= ACTION_ATTEMPTS; attempt += 1) {
    try {
      // eslint-disable-next-line no-await-in-loop
      const reading = await requestSharedPosition(onProgress);
      if (isCacheQuality(reading)) {
        updateCache(reading);
      }
      validateAccuracy(reading, { strict, allowLowAccuracy });
      return { ...reading, fromCache: false };
    } catch (error) {
      lastError = error;
      // Denied / disabled location will not fix itself: stop retrying.
      if (isPermissionError(error && error.code)) {
        break;
      }
      // Too slow or too rough: GPS is usually warmer on the next attempt.
      if (attempt < ACTION_ATTEMPTS) {
        // eslint-disable-next-line no-await-in-loop
        await wait(ACTION_RETRY_PAUSE_MS);
      }
    }
  }
  throw lastError;
}

/** Existing public API retained for components that require a fresh reading. */
export async function getBestPosition(
  onProgress,
  { strict = false, allowLowAccuracy = false } = {}
) {
  const reading = await samplePosition(onProgress);
  validateAccuracy(reading, { strict, allowLowAccuracy });
  return reading;
}

export function formatMeters(meters) {
  return meters >= 1000
    ? `${(meters / 1000).toFixed(1)} km`
    : `${Math.round(meters)} m`;
}

async function refreshCache() {
  if (!cacheRunning || document.hidden) {
    return;
  }
  syncCacheFromStorage();
  const leaseDelay = claimLeaderLease();
  if (leaseDelay > 0) {
    notifyStatus(cachedPosition ? "ready" : "locating");
    scheduleRefresh(leaseDelay);
    return;
  }
  notifyStatus(cachedPosition ? "refreshing" : "locating");
  try {
    const reading = await requestSharedPosition();
    // The background cache must be good enough for Check In. Check Out can
    // still accept a lower-accuracy fresh reading when no cache exists.
    validateAccuracy(reading);
    updateCache(reading);
    maintainLeaderLease();
    retryAttempt = 0;
    notifyStatus("ready");
    scheduleRefresh(REFRESH_MS);
  } catch (error) {
    maintainLeaderLease();
    const message = reduceLocationError(error);
    notifyStatus(
      isPermissionError(error && error.code) ? "blocked" : "retrying",
      message
    );
    if (isPermissionError(error && error.code)) {
      clearRefreshTimer();
      return;
    }
    const delay =
      RETRY_DELAYS_MS[Math.min(retryAttempt, RETRY_DELAYS_MS.length - 1)];
    retryAttempt += 1;
    scheduleRefresh(delay);
  }
}

function ensureCacheRuntime() {
  if (cacheRunning) {
    return;
  }
  cacheRunning = true;
  visibilityHandler = handleVisibilityChange;
  document.addEventListener("visibilitychange", visibilityHandler);
}

function requestSharedPosition(onProgress) {
  if (onProgress) {
    progressListeners.add(onProgress);
  }
  if (!activePositionPromise) {
    activePositionPromise = samplePosition(notifyProgress).finally(() => {
      activePositionPromise = undefined;
      progressListeners.clear();
    });
  }
  return activePositionPromise;
}

function samplePosition(onProgress) {
  const locationService = getLocationService();
  return locationService && locationService.isAvailable()
    ? sampleMobilePosition(locationService, onProgress)
    : sampleBrowserPosition(onProgress);
}

async function sampleMobilePosition(locationService, onProgress) {
  const deadline = Date.now() + WINDOW_MS;
  let best;
  let lastError;
  while (Date.now() < deadline) {
    try {
      // eslint-disable-next-line no-await-in-loop
      const result = await locationService.getCurrentPosition({
        enableHighAccuracy: true
      });
      best = better(
        best,
        toReading(result.coords, SOURCE_MOBILE, result.timestamp)
      );
      notify(onProgress, best);
      if (best.accuracy == null || best.accuracy <= TARGET_ACCURACY_M) {
        break;
      }
    } catch (error) {
      lastError = error;
      if (isPermissionError(error && error.code)) {
        break;
      }
    }
    // eslint-disable-next-line no-await-in-loop
    await wait(MOBILE_RETRY_MS);
  }
  if (!best) {
    throw locationError(lastError && lastError.code);
  }
  return best;
}

function sampleBrowserPosition(onProgress) {
  if (!navigator.geolocation) {
    return Promise.reject(locationError("UNAVAILABLE"));
  }
  return new Promise((resolve, reject) => {
    let best;
    let watchId;
    let timer;
    let done = false;
    const finish = (error) => {
      if (done) {
        return;
      }
      done = true;
      navigator.geolocation.clearWatch(watchId);
      clearTimeout(timer);
      if (best) {
        resolve(best);
      } else {
        reject(locationError(error && error.code));
      }
    };
    watchId = navigator.geolocation.watchPosition(
      (position) => {
        if (done) {
          return;
        }
        best = better(
          best,
          toReading(position.coords, SOURCE_BROWSER, position.timestamp)
        );
        notify(onProgress, best);
        if (best.accuracy <= TARGET_ACCURACY_M) {
          finish();
        }
      },
      (error) => {
        if (isPermissionError(error && error.code)) {
          finish(error);
        }
      },
      { enableHighAccuracy: true, timeout: WINDOW_MS, maximumAge: 0 }
    );
    // eslint-disable-next-line @lwc/lwc/no-async-operation
    timer = setTimeout(() => finish({ code: 3 }), WINDOW_MS);
  });
}

function updateCache(reading) {
  cachedPosition = {
    latitude: reading.latitude,
    longitude: reading.longitude,
    accuracy: reading.accuracy,
    source: reading.source,
    capturedAt: reading.capturedAt || new Date().toISOString()
  };
  persistCache();
}

/** Restores the current user's last reading across reloads, tabs and browser restarts. */
function hydrateCache() {
  if (cacheHydrated) {
    return;
  }
  cacheHydrated = true;
  try {
    const raw =
      window.localStorage.getItem(LOCAL_CACHE_KEY) ||
      window.sessionStorage.getItem(LOCAL_CACHE_KEY);
    if (!raw) {
      return;
    }
    const stored = JSON.parse(raw);
    if (!isValidStoredPosition(stored)) {
      window.localStorage.removeItem(LOCAL_CACHE_KEY);
      window.sessionStorage.removeItem(LOCAL_CACHE_KEY);
      return;
    }
    cachedPosition = {
      latitude: Number(stored.latitude),
      longitude: Number(stored.longitude),
      accuracy: stored.accuracy == null ? null : Number(stored.accuracy),
      source: stored.source,
      capturedAt: stored.capturedAt
    };
    // Move a cache created by the earlier session-only implementation.
    persistCache();
    window.sessionStorage.removeItem(LOCAL_CACHE_KEY);
  } catch {
    // Storage may be unavailable or contain invalid JSON; GPS still works in memory.
  }
}

function persistCache() {
  try {
    window.localStorage.setItem(
      LOCAL_CACHE_KEY,
      JSON.stringify(cachedPosition)
    );
  } catch {
    // Storage can be disabled by browser policy; keep using the in-memory cache.
  }
}

function isValidStoredPosition(position) {
  if (!position) {
    return false;
  }
  const latitude = Number(position.latitude);
  const longitude = Number(position.longitude);
  const accuracy = position.accuracy == null ? null : Number(position.accuracy);
  return (
    Number.isFinite(latitude) &&
    latitude >= -90 &&
    latitude <= 90 &&
    Number.isFinite(longitude) &&
    longitude >= -180 &&
    longitude <= 180 &&
    (accuracy == null || (Number.isFinite(accuracy) && accuracy >= 0)) &&
    (position.source === SOURCE_MOBILE || position.source === SOURCE_BROWSER) &&
    typeof position.capturedAt === "string" &&
    Number.isFinite(Date.parse(position.capturedAt))
  );
}

/** True when there is no cache or the cached reading is older than CACHE_MAX_AGE_MS. */
function isCacheExpired() {
  if (!cachedPosition) {
    return true;
  }
  const age = Date.now() - Date.parse(cachedPosition.capturedAt);
  // A time far in the future (wrong device clock) would otherwise never expire.
  return !Number.isFinite(age) || age > CACHE_MAX_AGE_MS || age < -CLOCK_SKEW_MS;
}

function shouldRefreshImmediately() {
  if (!cachedPosition) {
    return true;
  }
  return (
    Date.now() - Date.parse(cachedPosition.capturedAt) >
    IMMEDIATE_REFRESH_AGE_MS
  );
}

function scheduleNextRefresh() {
  syncCacheFromStorage();
  if (shouldRefreshImmediately()) {
    scheduleRefresh(0);
    return;
  }
  notifyStatus("ready");
  scheduleRefresh(REFRESH_MS);
}

/**
 * Elects one visible browser tab to request GPS. The lease avoids every open
 * Salesforce tab starting the same 40-second location request.
 * Returns 0 for the leader, otherwise the delay until the next election.
 */
function claimLeaderLease() {
  try {
    const now = Date.now();
    const current = readLeaderLease();
    if (current && current.owner !== INSTANCE_ID && current.expiresAt > now) {
      return Math.max(1000, current.expiresAt - now + 100);
    }
    renewLeaderLease();
    const confirmed = readLeaderLease();
    return confirmed && confirmed.owner === INSTANCE_ID ? 0 : 1000;
  } catch {
    // If storage is restricted, allow this tab to keep the cache working.
    return 0;
  }
}

function renewLeaderLease() {
  try {
    window.localStorage.setItem(
      LEADER_KEY,
      JSON.stringify({
        owner: INSTANCE_ID,
        expiresAt: Date.now() + LEADER_LEASE_MS
      })
    );
  } catch {
    // Cross-tab leadership is an optimization; GPS still works without it.
  }
}

function maintainLeaderLease() {
  if (cacheRunning && !document.hidden) {
    renewLeaderLease();
  } else {
    releaseLeaderLease();
  }
}

function readLeaderLease() {
  const raw = window.localStorage.getItem(LEADER_KEY);
  if (!raw) {
    return undefined;
  }
  try {
    const lease = JSON.parse(raw);
    return lease &&
      typeof lease.owner === "string" &&
      Number.isFinite(Number(lease.expiresAt))
      ? { owner: lease.owner, expiresAt: Number(lease.expiresAt) }
      : undefined;
  } catch {
    return undefined;
  }
}

function releaseLeaderLease() {
  try {
    const current = readLeaderLease();
    if (current && current.owner === INSTANCE_ID) {
      window.localStorage.removeItem(LEADER_KEY);
    }
  } catch {
    // Nothing to release when browser storage is unavailable.
  }
}

/** Pulls a newer reading written by another browser tab without using blocked Window events. */
function syncCacheFromStorage() {
  try {
    const raw = window.localStorage.getItem(LOCAL_CACHE_KEY);
    if (!raw) {
      return;
    }
    const stored = JSON.parse(raw);
    if (!isValidStoredPosition(stored)) {
      return;
    }
    if (
      cachedPosition &&
      Date.parse(stored.capturedAt) < Date.parse(cachedPosition.capturedAt)
    ) {
      return;
    }
    cachedPosition = {
      latitude: Number(stored.latitude),
      longitude: Number(stored.longitude),
      accuracy: stored.accuracy == null ? null : Number(stored.accuracy),
      source: stored.source,
      capturedAt: stored.capturedAt
    };
  } catch {
    // Ignore unavailable or malformed storage and retain the in-memory cache.
  }
}

function validateAccuracy(
  reading,
  { strict = false, allowLowAccuracy = false } = {}
) {
  if (allowLowAccuracy) {
    return;
  }
  const limit =
    strict || reading.source === SOURCE_MOBILE
      ? MAX_ACCURACY_M
      : MAX_BROWSER_ACCURACY_M;
  if (reading.accuracy != null && reading.accuracy > limit) {
    const error = new Error(inaccurateMessage(reading, limit));
    error.code = "LOW_ACCURACY";
    throw error;
  }
}

function isCacheQuality(reading) {
  try {
    validateAccuracy(reading);
    return true;
  } catch {
    return false;
  }
}

function handleVisibilityChange() {
  if (document.hidden) {
    clearRefreshTimer();
    releaseLeaderLease();
    notifyStatus("paused");
  } else {
    retryAttempt = 0;
    scheduleNextRefresh();
  }
}

function scheduleRefresh(delay) {
  if (!cacheRunning || document.hidden) {
    return;
  }
  clearRefreshTimer();
  // eslint-disable-next-line @lwc/lwc/no-async-operation
  refreshTimer = setTimeout(refreshCache, delay);
}

function clearRefreshTimer() {
  if (refreshTimer) {
    clearTimeout(refreshTimer);
    refreshTimer = undefined;
  }
}

function notifyProgress(reading) {
  progressListeners.forEach((listener) => notify(listener, reading));
}

function notify(onProgress, reading) {
  if (onProgress && reading) {
    onProgress(reading);
  }
}

function notifyStatus(state, errorMessage) {
  statusListeners.forEach((listener) =>
    notifyOne(listener, state, errorMessage)
  );
}

function notifyOne(listener, state, errorMessage) {
  if (listener) {
    listener({ state, position: getCachedPosition(), errorMessage });
  }
}

function toReading(coords, source, timestamp) {
  const reportedAccuracy =
    coords.accuracy == null ? null : Number(coords.accuracy);
  // Salesforce mobile can return -1 when the device didn't report accuracy.
  // Treat that mobile-only sentinel as absent; Apex permits missing mobile
  // accuracy but correctly rejects a negative value.
  const accuracy =
    source === SOURCE_MOBILE && reportedAccuracy === -1
      ? null
      : reportedAccuracy;
  const measuredAt = Number(timestamp);
  return {
    latitude: Number(coords.latitude),
    longitude: Number(coords.longitude),
    accuracy,
    source,
    capturedAt: new Date(
      Number.isFinite(measuredAt) && measuredAt > 0 ? measuredAt : Date.now()
    ).toISOString()
  };
}

function better(current, candidate) {
  if (!current) {
    return candidate;
  }
  if (candidate.accuracy == null) {
    return current.accuracy == null ? candidate : current;
  }
  return current.accuracy == null || candidate.accuracy < current.accuracy
    ? candidate
    : current;
}

function isPermissionError(code) {
  return (
    code === 1 ||
    code === "USER_DENIED_PERMISSION" ||
    code === "USER_DISABLED_PERMISSION" ||
    code === "LOCATION_SERVICE_DISABLED" ||
    code === "userDeniedPermission" ||
    code === "userDisabledPermissions" ||
    code === "locationServiceDisabled"
  );
}

function inaccurateMessage(reading, limit) {
  const accuracy = `±${formatMeters(reading.accuracy)}`;
  if (limit === MAX_ACCURACY_M && reading.source === SOURCE_BROWSER) {
    return (
      `Your computer's location (${accuracy}) is not precise enough to save as the customer's location, ` +
      `which needs ±${MAX_ACCURACY_M} m or better. Use the Salesforce mobile app at the customer's shop.`
    );
  }
  if (reading.source === SOURCE_MOBILE) {
    return `GPS signal is too weak (${accuracy}). Step outside or near a window, wait a few seconds and try again.`;
  }
  return (
    `Your computer's location is not accurate enough (${accuracy}). Turn on WiFi and Windows location ` +
    "(Settings → Privacy & security → Location), allow location for this site, then try again. " +
    "For field visits, use the Salesforce mobile app."
  );
}

function locationError(code) {
  const error = new Error(locationErrorMessage(code));
  error.code = code;
  return error;
}

function reduceLocationError(error) {
  return error && error.message
    ? error.message
    : "Your location is unavailable right now.";
}

function locationErrorMessage(code) {
  switch (code) {
    case 1:
    case "USER_DENIED_PERMISSION":
    case "USER_DISABLED_PERMISSION":
    case "userDeniedPermission":
    case "userDisabledPermissions":
      return "Location permission was denied. Allow location access for Salesforce and try again.";
    case "LOCATION_SERVICE_DISABLED":
    case "locationServiceDisabled":
      return "Location services are turned off. Turn on location and try again.";
    case 3:
      return "Getting your location took too long. Move to an open area and try again.";
    default:
      return "Your location is unavailable right now. Please try again.";
  }
}

function wait(milliseconds) {
  // eslint-disable-next-line @lwc/lwc/no-async-operation
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}