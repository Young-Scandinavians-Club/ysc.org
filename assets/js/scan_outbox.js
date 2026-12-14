// On-device outbox for QR scans.
//
// The check-in desk often has weak wifi. Every scan is written here first and
// only removed once the server acknowledges it, so a scan made while the
// socket is down (or whose reply was lost) is re-sent instead of vanishing.
// Each entry carries a client-generated `id`; the server stores it on the scan
// record and answers a re-send with the original outcome, so retries are safe.

const MAX_ENTRY_AGE_MS = 12 * 60 * 60 * 1000;

function defaultUuid() {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID();
  }
  let id = "";
  for (let i = 0; i < 32; i++) {
    id += Math.floor(Math.random() * 16).toString(16);
  }
  return id;
}

// localStorage can throw (private mode, quota, disabled). Fall back to memory
// so scanning still works; the outbox just won't survive a reload.
function pickStorage() {
  try {
    const probe = "__ysc_outbox_probe__";
    window.localStorage.setItem(probe, "1");
    window.localStorage.removeItem(probe);
    return window.localStorage;
  } catch (_) {
    const mem = new Map();
    return {
      getItem: (k) => (mem.has(k) ? mem.get(k) : null),
      setItem: (k, v) => mem.set(k, String(v)),
      removeItem: (k) => mem.delete(k),
    };
  }
}

export function createScanOutbox(key, options = {}) {
  const storage = options.storage || pickStorage();
  const now = options.now || (() => Date.now());
  const uuid = options.uuid || defaultUuid;

  function load() {
    try {
      const parsed = JSON.parse(storage.getItem(key) || "[]");
      if (!Array.isArray(parsed)) return [];
      const cutoff = now() - MAX_ENTRY_AGE_MS;
      return parsed.filter(
        (e) => e && typeof e.id === "string" && typeof e.data === "string" && e.ts > cutoff
      );
    } catch (_) {
      return [];
    }
  }

  let entries = load();

  function persist() {
    try {
      if (entries.length === 0) {
        storage.removeItem(key);
      } else {
        storage.setItem(key, JSON.stringify(entries));
      }
    } catch (_) {
      // Quota or storage failure: keep going from memory.
    }
  }

  return {
    all: () => entries.slice(),
    size: () => entries.length,

    // Returns the new entry, or null when the same code is already waiting
    // (the camera re-reads a code while the guest holds it up).
    add(data) {
      if (entries.some((e) => e.data === data)) return null;
      const entry = { id: uuid(), data, ts: now(), attempts: 0 };
      entries.push(entry);
      persist();
      return entry;
    },

    remove(id) {
      entries = entries.filter((e) => e.id !== id);
      persist();
    },

    recordAttempt(id) {
      const entry = entries.find((e) => e.id === id);
      if (entry) {
        entry.attempts += 1;
        persist();
        return entry.attempts;
      }
      return 0;
    },
  };
}
