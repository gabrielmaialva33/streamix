export const ALLOWED_EMBED_ORIGINS = new Set(["https://bingeapi.st", "https://www.viduki.net"]);

function finiteSeconds(value, { positive = false } = {}) {
  const seconds = Number(value);
  if (!Number.isFinite(seconds)) return null;
  if (positive ? seconds <= 0 : seconds < 0) return null;
  return seconds;
}

function progressAction(watched, duration) {
  const currentTime = finiteSeconds(watched);
  const totalDuration = finiteSeconds(duration, { positive: true });
  if (currentTime === null || totalDuration === null) return null;

  return {
    type: "progress",
    currentTime: Math.min(currentTime, totalDuration),
    duration: totalDuration,
  };
}

function matchingSnapshots(data, externalId) {
  if (!data || typeof data !== "object" || Array.isArray(data)) return [];
  const snapshots = Object.values(data).filter(
    (snapshot) => snapshot && typeof snapshot === "object" && !Array.isArray(snapshot),
  );
  const expectedId = String(externalId || "");
  const exactMatches = snapshots.filter((snapshot) => String(snapshot.id || "") === expectedId);

  return exactMatches.length > 0 ? exactMatches : snapshots.length === 1 ? snapshots : [];
}

function vidukiProgress(data, identity) {
  const snapshots = matchingSnapshots(data, identity.externalId);

  if (identity.contentType === "episode") {
    const episodeKey = `s${identity.season}e${identity.episode}`;

    for (const snapshot of snapshots) {
      const episodeProgress = snapshot.show_progress?.[episodeKey]?.progress;
      const action = progressAction(episodeProgress?.watched, episodeProgress?.duration);
      if (action) return action;
    }

    return null;
  }

  for (const snapshot of snapshots) {
    const action = progressAction(snapshot.progress?.watched, snapshot.progress?.duration);
    if (action) return action;
  }

  return null;
}

export function createEmbedMessageTranslator(identity) {
  let bingeDuration = null;

  return {
    translate(message) {
      const origin = message?.origin;
      const data = message?.data;
      if (!ALLOWED_EMBED_ORIGINS.has(origin) || !data || typeof data !== "object") return [];

      if (origin === "https://bingeapi.st") {
        if (data.source !== "bingeapi_player") return [];

        if (data.event === "duration") {
          bingeDuration = finiteSeconds(data.info, { positive: true });
          return [];
        }

        if (data.event === "time") {
          const action = progressAction(data.info, bingeDuration);
          return action ? [action] : [];
        }

        if (data.event === "error") {
          return [{ type: "error", reason: "BingeAPI não conseguiu reproduzir esta fonte." }];
        }

        return [];
      }

      if (data.type === "viduki:all-servers-failed") {
        return [{ type: "error", reason: "Viduki esgotou os servidores desta fonte." }];
      }

      if (data.type === "MEDIA_DATA") {
        const action = vidukiProgress(data.data, identity);
        return action ? [action] : [];
      }

      return [];
    },
  };
}
