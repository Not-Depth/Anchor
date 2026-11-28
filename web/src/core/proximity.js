// This consumes synthetic readings in the web app. It does not estimate depth
// from a webcam; a fake estimate would misrepresent the native LiDAR feature.
export class ProximityPolicy {
  constructor(threshold) {
    this.threshold = threshold;
    this.near = false;
    this.lastAlert = -Infinity;
    this.unreliableSince = null;
    this.hadReading = false;
    this.reportedLoss = false;
  }

  update(distance, now) {
    if (!Number.isFinite(distance) || distance < 0) {
      if (!this.hadReading || this.reportedLoss) return null;
      this.unreliableSince ??= now;
      if (now - this.unreliableSince >= 1000) {
        this.reportedLoss = true;
        this.near = false;
        return 'unreliable';
      }
      return null;
    }
    this.hadReading = true;
    this.unreliableSince = null;
    if (this.reportedLoss) {
      this.reportedLoss = false;
      this.near = false;
      return 'restored';
    }
    if (this.near && distance > this.threshold + 0.25) this.near = false;
    else if (this.near || distance <= this.threshold) {
      if (!this.near || now - this.lastAlert >= 3000) {
        this.near = true;
        this.lastAlert = now;
        return 'near';
      }
    }
    return null;
  }
}

// Spoken nearby messages. They match the iPhone app word for word, so the recorded
// Anchor voice has a clip for each one.
export const BACK_UP_DISTANCE = 0.5;
export const DEPTH_UNAVAILABLE = 'Depth readings unavailable. Alerts paused.';
export const DEPTH_RESTORED = 'Depth readings restored.';

/** A distance rounded to the tenth of a meter it is shown and spoken as. */
export function depthTenths(meters) {
  return Math.round(meters * 10) / 10;
}

/** "Warning, object 0.8 meters away." Within 0.5 m it adds "Back up." */
export function proximityWarning(meters) {
  const tenths = depthTenths(meters);
  const warning = `Warning, object ${tenths.toFixed(1)} meters away.`;
  return tenths <= BACK_UP_DISTANCE ? `${warning} Back up.` : warning;
}
