(() => {
    "use strict";

    const scoreElement = document.getElementById("score");
    const viewportElement = document.getElementById("viewport");
    const scoreFollowOffset = (height) => -Math.round(Math.max(0, Number(height) || 0) * 0.42);
    const LONG_PRESS_MILLISECONDS = 600;
    const POSITION_POST_INTERVAL_MILLISECONDS = 50;
    let reproductionGeneration = 0;
    let scoreLoadID = null;
    let playRequestID = null;
    let incomingScore = null;
    let backingTransfer = null;
    let backingRevision = 0;
    const post = (event, payload) => {
        const handler = window.webkit?.messageHandlers?.riffloop;
        if (handler) {
            const transportEvent = event === "playerStateChanged" || event === "playerFinished" || event === "rangeLoopCompleted";
            handler.postMessage({ event, ...(payload === undefined ? {} : { payload }), scoreLoadID,
                ...(transportEvent ? { playRequestID } : {}), observedLoadGeneration: reproductionGeneration, javascriptMilliseconds: performance.now() });
        }
    };
    const syncMonitor = window.RiffLoopSyncMonitor.create({ report: post });
    // Transport helpers are also exercised in isolation by the playback tests.
    globalThis.riffloopSyncMonitor = syncMonitor;
    window.addEventListener("error", (event) => {
        post("reproductionError", { type: "error", message: String(event.message), file: event.filename, line: event.lineno, stack: String(event.error?.stack || "") });
    });
    window.addEventListener("unhandledrejection", (event) => {
        post("reproductionError", { type: "unhandledrejection", message: String(event.reason?.stack || event.reason) });
    });
    let reproductionScrollTimer;
    viewportElement.addEventListener("scroll", () => {
        clearTimeout(reproductionScrollTimer);
        reproductionScrollTimer = setTimeout(() => post("reproductionViewport", {
            top: viewportElement.scrollTop, left: viewportElement.scrollLeft,
            width: viewportElement.clientWidth, height: viewportElement.clientHeight
        }), 250);
    }, { passive: true });
    const errorMessage = (error) => error?.message || String(error);
    const usesNativeBacking = Boolean(window.webkit?.messageHandlers?.riffloop);

    const api = new alphaTab.AlphaTabApi(scoreElement, {
        core: {
            scriptFile: new URL("./alphaTab.min.js", window.location.href).href,
            fontDirectory: "./font/",
            useWorkers: true,
            enableLazyLoading: true,
            includeNoteBounds: true
        },
        display: {
            layoutMode: alphaTab.LayoutMode.Page,
            staveProfile: alphaTab.StaveProfile.ScoreTab,
            barsPerRow: -1,
            scale: 0.82
        },
        notation: {
            // Leave room for downward H/P labels between the low strings and beams.
            rhythmHeight: 50
        },
        player: {
            // Keep the rendered score on the synthesizer clock. Some GP files contain a
            // very short embedded backing clip; using that clip as the visible player's
            // clock makes the cursor stop as soon as the clip ends.
            playerMode: alphaTab.PlayerMode.EnabledSynthesizer,
            soundFont: null,
            scrollElement: "#viewport",
            scrollMode: alphaTab.ScrollMode.Off,
            scrollOffsetY: scoreFollowOffset(viewportElement.clientHeight || window.innerHeight),
            enableCursor: true,
            enableAnimatedBeatCursor: true,
            enableElementHighlighting: true,
            enableUserInteraction: true
        }
    });
    const synthApi = new alphaTab.AlphaTabApi(document.getElementById("synth-score"), {
        core: {
            scriptFile: new URL("./alphaTab.min.js", window.location.href).href,
            fontDirectory: "./font/",
            useWorkers: true
        },
        display: { scale: 0.1 },
        player: {
            // This hidden player is only started when the score has a backing track.
            playerMode: alphaTab.PlayerMode.EnabledAutomatic,
            soundFont: null,
            enableCursor: false,
            enableUserInteraction: false
        }
    });
    const beginInvoke = api.uiFacade.beginInvoke.bind(api.uiFacade);
    api.uiFacade.beginInvoke = action => beginInvoke(() => {
        try { action(); } catch (error) {
            post("reproductionError", { type: "renderer_callback", message: String(error), stack: String(error?.stack || "") });
            throw error;
        }
    });
    // Temporary diagnostics for GP backing audio on a physical iPad. Remove after
    // the WebKit/native output breakpoint has been identified.
    const mediaSnapshot = (media) => {
        const mediaElements = Array.from(document.querySelectorAll("audio"));
        return ({
        hasMedia: Boolean(media),
        mediaIndex: media ? mediaElements.indexOf(media) : -1,
        mediaCount: mediaElements.length,
        paused: media?.paused ?? null,
        ended: media?.ended ?? null,
        currentTime: Number(media?.currentTime ?? 0),
        duration: Number(media?.duration ?? 0),
        readyState: media?.readyState ?? null,
        networkState: media?.networkState ?? null,
        muted: media?.muted ?? null,
        volume: media?.volume ?? null,
        playbackRate: media?.playbackRate ?? null,
        errorCode: media?.error?.code ?? null,
        errorMessage: media?.error?.message ?? null,
        actualPlayerMode: Number(synthApi.actualPlayerMode),
        playerState: Number(synthApi.playerState),
        apiTime: Number(synthApi.timePosition),
        masterVolume: Number(synthApi.masterVolume),
        visibility: document.visibilityState
        });
    };
    const postBackingDiagnostic = (stage, media = document.querySelector("audio"), extra = {}) => {
        post("diagnostic", {
            message: JSON.stringify({ stage, ...mediaSnapshot(media), ...extra })
        });
    };
    const backingAudioMimeType = (bytes) => {
        if (!bytes || bytes.length < 4) return null;
        if (
            (bytes[0] === 0x49 && bytes[1] === 0x44 && bytes[2] === 0x33)
            || (bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0)
        ) return "audio/mpeg";
        if (bytes[0] === 0x52 && bytes[1] === 0x49 && bytes[2] === 0x46 && bytes[3] === 0x46) {
            return "audio/wav";
        }
        if (bytes[0] === 0x4f && bytes[1] === 0x67 && bytes[2] === 0x67 && bytes[3] === 0x53) {
            return "audio/ogg";
        }
        if (bytes[0] === 0x66 && bytes[1] === 0x4c && bytes[2] === 0x61 && bytes[3] === 0x43) {
            return "audio/flac";
        }
        if (
            bytes.length >= 8
            && bytes[4] === 0x66 && bytes[5] === 0x74 && bytes[6] === 0x79 && bytes[7] === 0x70
        ) return "audio/mp4";
        return null;
    };
    const bytesToBase64 = (bytes) => {
        if (typeof bytes.toBase64 === "function") return bytes.toBase64();
        let binary = "";
        const chunkSize = 0x8000;
        for (let offset = 0; offset < bytes.length; offset += chunkSize) {
            binary += String.fromCharCode(...bytes.subarray(offset, offset + chunkSize));
        }
        return btoa(binary);
    };
    const nativeBackingPayload = (score) => {
        const bytes = score?.backingTrack?.rawAudioFile;
        const mimeType = backingAudioMimeType(bytes);
        if (!mimeType) return null;
        const syncPoints = Array.from(
            alphaTab.midi.MidiFileGenerator.generateSyncPoints(score, false),
            (point) => ({
                synthTime: Number(point.synthTime),
                syncTime: Number(point.syncTime)
            })
        ).filter((point) => Number.isFinite(point.synthTime) && Number.isFinite(point.syncTime));
        if (bytes.length > 1024 * 1024) return { mimeType, byteLength: bytes.length, syncPoints };
        return { mimeType, data: bytesToBase64(bytes), syncPoints };
    };
    const probeTypedBackingMetadata = (score) => {
        const bytes = score?.backingTrack?.rawAudioFile;
        if (!bytes?.length) return;

        const isMp3 = (
            (bytes[0] === 0x49 && bytes[1] === 0x44 && bytes[2] === 0x33)
            || (bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0)
        );
        if (!isMp3) {
            postBackingDiagnostic("typed-probe-skipped", undefined, { reason: "not-mp3" });
            return;
        }

        const probe = document.createElement("audio");
        probe.dataset.riffloopDiagnosticProbe = "true";
        probe.preload = "metadata";
        probe.style.display = "none";
        document.body.appendChild(probe);
        const probeUrl = URL.createObjectURL(new Blob([bytes], { type: "audio/mpeg" }));
        let finished = false;
        const finish = (stage) => {
            if (finished) return;
            finished = true;
            postBackingDiagnostic(stage, probe, { probeMime: "audio/mpeg" });
            window.setTimeout(() => {
                probe.removeAttribute("src");
                probe.load();
                probe.remove();
                URL.revokeObjectURL(probeUrl);
            }, 0);
        };
        probe.addEventListener("loadedmetadata", () => finish("typed-probe-loadedmetadata"), { once: true });
        probe.addEventListener("error", () => finish("typed-probe-error"), { once: true });
        window.setTimeout(() => finish("typed-probe-timeout"), 3000);
        probe.src = probeUrl;
        probe.load();
    };
    const originalMediaPlay = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function (...argumentsList) {
        const media = this;
        postBackingDiagnostic("media-play-called", media);
        let result;
        try {
            result = originalMediaPlay.apply(media, argumentsList);
        } catch (error) {
            postBackingDiagnostic("media-play-threw", media, { thrown: errorMessage(error) });
            throw error;
        }
        if (result && typeof result.then === "function") {
            result.then(
                () => {
                    postBackingDiagnostic("media-play-resolved", media);
                    window.setTimeout(() => postBackingDiagnostic("media-after-500ms", media), 500);
                    window.setTimeout(() => postBackingDiagnostic("media-after-2000ms", media), 2000);
                },
                (error) => postBackingDiagnostic("media-play-rejected", media, {
                    rejection: errorMessage(error)
                })
            );
        }
        return result;
    };
    for (const eventName of [
        "loadedmetadata", "canplay", "play", "playing", "pause", "waiting",
        "stalled", "suspend", "emptied", "ended", "error"
    ]) {
        document.addEventListener(eventName, (event) => {
            if (!(event.target instanceof HTMLMediaElement)) return;
            if (event.target.dataset.riffloopDiagnosticProbe === "true") return;
            postBackingDiagnostic(`media-event-${eventName}`, event.target);
        }, true);
    }
    const createSynthOutputController = (playerApi) => {
        const tracks = new Map();
        const requestedVolumes = new Map();
        const requestedMutes = new Map();
        let enabled = true;
        let masterVolume = 0.75;
        const clampVolume = (value) => Math.min(16, Math.max(0, Number(value) || 0));
        const applyVolume = (track) => {
            const requested = requestedVolumes.get(track.index) ?? 1;
            playerApi.changeTrackVolume([track], requested * masterVolume);
        };
        const applyMute = (track) => {
            playerApi.changeTrackMute(
                [track],
                !enabled || Boolean(requestedMutes.get(track.index))
            );
        };
        const applyTrack = (track) => {
            applyVolume(track);
            applyMute(track);
        };
        const reset = (scoreTracks) => {
            tracks.clear();
            requestedVolumes.clear();
            requestedMutes.clear();
            playerApi.masterVolume = 1;
            for (const track of scoreTracks || []) {
                tracks.set(track.index, track);
                requestedVolumes.set(
                    track.index,
                    clampVolume(Number(track.playbackInfo?.volume ?? 16) / 16)
                );
                requestedMutes.set(track.index, Boolean(track.playbackInfo?.isMute));
                applyTrack(track);
            }
        };
        const setMasterVolume = (volume) => {
            masterVolume = clampVolume(volume);
            for (const track of tracks.values()) applyVolume(track);
        };
        const restoreVolumes = () => {
            for (const track of tracks.values()) applyVolume(track);
        };
        const setEnabled = (value) => {
            enabled = Boolean(value);
            for (const track of tracks.values()) applyMute(track);
        };
        const setTrackVolume = (index, volume) => {
            requestedVolumes.set(Number(index), clampVolume(volume));
            const track = tracks.get(Number(index));
            if (track) applyTrack(track);
        };
        const setTrackMute = (index, muted) => {
            requestedMutes.set(Number(index), Boolean(muted));
            const track = tracks.get(Number(index));
            if (track) applyTrack(track);
        };
        return { reset, setMasterVolume, restoreVolumes, setEnabled, setTrackVolume, setTrackMute };
    };
    const synthOutput = createSynthOutputController(api);
    let backingEnabled = true;
    let backingVolume = 0.75;
    let soundFontBytes = null;
    let preparedTrackTimbres = [];
    let trackTimbres = [];
    let committedRange = null;
    let rangeLoopingEnabled = false;
    let wholeSongLoopingEnabled = false;
    let loopCountInEnabled = false;
    let loadedScoreBytes = null;
    let metronomeSubdivisionFactor = 1;
    let metronomeMasterVolume = 0;
    let countInMasterVolume = 0;
    let countInAccents = ["strong", "normal", "normal", "normal"];
    let loopTransitioning = false;
    let beatAccents = ["strong", "normal", "normal", "normal"];
    let scoreHasLoaded = false;
    let didNotifyPlayerReady = false;
    let mainPlayerReadyForScore = false;
    let backingPlayerReadyForScore = false;
    let pendingRangeHighlight = null;
    let lastPositionPostTime = Number.NEGATIVE_INFINITY;
    const metronomeAccent = (pulse) => {
        const factor = Math.max(1, metronomeSubdivisionFactor);
        if (pulse % factor !== 0) return "subdivision";
        return beatAccents[Math.floor(pulse / factor)]
            || (pulse === 0 ? "strong" : "normal");
    };
    const metronomeGain = (pulse) => {
        const accent = metronomeAccent(pulse);
        if (accent === "strong") return 0.95;
        if (accent === "subAccent") return 0.74;
        if (accent === "normal") return 0.60;
        if (accent === "subdivision") return 0.50;
        return 0;
    };
    const applyMetronomeVolume = () => {
        api.metronomeVolume = metronomeMasterVolume * 1.6;
        synthApi.metronomeVolume = 0;
    };
    const metronomeControlValue = (pulse) => Math.round(
        Math.cbrt(Math.max(0, metronomeGain(pulse))) * 127
    );
    // Sonivox's click is a very short high-frequency sample. Lower it into the
    // audible woodblock range; controls still run inside the synth buffer clock.
    const metronomePitchRange = 36;
    const metronomePitchSemitones = (pulse) => {
        const accent = metronomeAccent(pulse);
        if (accent === "strong") return -16;
        if (accent === "subAccent") return -23;
        if (accent === "normal") return -28;
        if (accent === "subdivision") return -35;
        return 0;
    };
    const metronomePitchWheel = (pulse) => Math.round(
        8_192 + (metronomePitchSemitones(pulse) / metronomePitchRange) * 8_191
    );
    const addMetronomeAccentControls = (midiFile) => {
        const events = Array.from(midiFile.events).sort((left, right) => left.tick - right.tick);
        const maxChannel = events.reduce((maximum, event) => (
            Number.isFinite(event.channel)
            && (event instanceof alphaTab.midi.NoteOnEvent
                || event instanceof alphaTab.midi.ProgramChangeEvent)
                ? Math.max(maximum, Number(event.channel))
                : maximum
        ), 0);
        const metronomeChannel = maxChannel + 1;
        let metronomeLengthInTicks = 0;
        let metronomeCount = 0;
        let metronomeTick = Number.isFinite(Number(midiFile.tickShift))
            ? Number(midiFile.tickShift)
            : 0;
        let added = 0;

        for (const [controller, value] of [
            [alphaTab.midi.ControllerType.RegisteredParameterCourse, 0],
            [alphaTab.midi.ControllerType.RegisteredParameterFine, 0],
            [alphaTab.midi.ControllerType.DataEntryCoarse, metronomePitchRange],
        ]) {
            midiFile.addEvent(new alphaTab.midi.ControlChangeEvent(
                0,
                metronomeTick,
                metronomeChannel,
                controller,
                value
            ));
        }

        for (const event of events) {
            const eventTick = Number(event.tick);
            if (!Number.isFinite(eventTick)) continue;
            while (metronomeLengthInTicks > 0 && metronomeTick < eventTick) {
                const pulse = Math.floor(metronomeTick / metronomeLengthInTicks)
                    % Math.max(1, metronomeCount);
                midiFile.addEvent(new alphaTab.midi.PitchBendEvent(
                    0,
                    metronomeTick,
                    metronomeChannel,
                    metronomePitchWheel(pulse)
                ));
                midiFile.addEvent(new alphaTab.midi.ControlChangeEvent(
                    0,
                    metronomeTick,
                    metronomeChannel,
                    alphaTab.midi.ControllerType.VolumeCoarse,
                    metronomeControlValue(pulse)
                ));
                metronomeTick += metronomeLengthInTicks;
                added += 1;
            }
            if (event instanceof alphaTab.midi.TimeSignatureEvent) {
                metronomeCount = Math.max(1, Number(event.numerator) || 1);
                const denominator = Math.pow(2, Number(event.denominatorIndex));
                metronomeLengthInTicks = Math.max(
                    1,
                    Math.floor(Number(midiFile.division) * (4 / denominator))
                );
            }
        }
        return added;
    };
    const reinforceLongLegatoTargets = (midiFile, score) => {
        if (!score) return 0;
        let reinforcedCount = 0;
        for (const track of score.tracks) {
            for (const staff of track.staves) {
                for (const bar of staff.bars) {
                    for (const voice of bar.voices) {
                        for (const beat of voice.beats) {
                            for (const note of beat.notes) {
                                const origin = note.slideOrigin;
                                if (
                                    origin?.slideOutType !== alphaTab.model.SlideOutType.Legato
                                    || origin.slideOrigin?.slideOutType !== alphaTab.model.SlideOutType.Legato
                                ) continue;
                                const tick = Number(beat.absolutePlaybackStart) + Number(midiFile.tickShift || 0);
                                const duration = Math.max(2, Number(beat.playbackDuration) || 0);
                                const noteKey = Number(note.realValue);
                                const trackIndex = Number(track.index);
                                const channel = Number(track.playbackInfo?.primaryChannel) || 0;
                                const velocity = Math.max(32, Math.min(72, Number(note.dynamics ?? 4) * 16 - 9));
                                midiFile.addEvent(new alphaTab.midi.NoteBendEvent(
                                    trackIndex, tick, channel, noteKey, 0x80000000
                                ));
                                midiFile.addEvent(new alphaTab.midi.NoteOnEvent(
                                    trackIndex, tick, channel, noteKey, velocity
                                ));
                                midiFile.addEvent(new alphaTab.midi.NoteOffEvent(
                                    trackIndex, tick + duration - 1, channel, noteKey, velocity
                                ));
                                reinforcedCount += 1;
                            }
                        }
                    }
                }
            }
        }
        return reinforcedCount;
    };
    // Use playback occurrences (including repeats), not the printed bar index.
    const snappedStartTick = (tick, bars, speed, subdivision, range) => {
        const bar = bars?.find(b => tick >= b.start && tick < b.end);
        if (!bar || !(speed > 0)) return tick;
        const step = 3840 / (bar.masterBar.timeSignatureDenominator * subdivision);
        const target = Math.min(bar.end, bar.start + Math.round((tick - bar.start) / step) * step);
        if (target === tick || (target === bar.end && !bar.nextMasterBar)) return tick;
        if (range && (target < range.startTick || target >= range.endTick)) return tick;
        const tempo = bar.tempoChanges.findLast(c => c.tick <= Math.min(tick, target))?.tempo;
        if (!(tempo > 0)) return tick;
        // Cover two ticks of bookmark drift on fine subdivisions without
        // crossing 10 ms or a tenth of even the shortest pulse.
        const pulseWindow = Math.min(step * 0.1, Math.max(2, step * 0.05));
        const tolerance = Math.min(10 * tempo * speed * 960 / 60000, pulseWindow);
        return Math.abs(tick - target) <= tolerance ? target : tick;
    };
    const configureMetronomeEvents = (playerApi) => {
        playerApi.midiLoad.on((midiFile) => {
            if (metronomeSubdivisionFactor !== 1) {
                const denominatorOffset = Math.log2(metronomeSubdivisionFactor);
                for (const event of midiFile.events) {
                    if (event instanceof alphaTab.midi.TimeSignatureEvent) {
                        event.numerator *= metronomeSubdivisionFactor;
                        event.denominatorIndex += denominatorOffset;
                    }
                }
            }
            addMetronomeAccentControls(midiFile);
            reinforceLongLegatoTargets(midiFile, api.score);
            window.RiffLoopTimbre.apply(midiFile, api.score, trackTimbres, alphaTab);
        });
    };
    window.RiffLoopAudio.installPedal(api,alphaTab);
    window.RiffLoopAudio.installPedal(synthApi,alphaTab);
    configureMetronomeEvents(api);
    applyMetronomeVolume();
    const canUseBacking = () => Boolean(api.score?.backingTrack);
    const backingMediaElement = () => document.querySelector("audio");
    const resumeBackingMedia = () => {
        const media = backingMediaElement();
        if (!media || !media.paused) return false;
        const result = media.play();
        if (result && typeof result.catch === "function") {
            result.catch((error) => postBackingDiagnostic("media-resume-rejected", media, {
                rejection: errorMessage(error)
            }));
        }
        return true;
    };
    const pauseBackingMedia = () => {
        const media = backingMediaElement();
        if (!media || media.paused) return false;
        media.pause();
        return true;
    };
    const createBackingAligner = (deps) => {
        const { synthApi, canUseBacking } = deps;
        const align = (scoreTime) => {
            const target = Number(scoreTime);
            if (!canUseBacking() || !Number.isFinite(target)) return false;
            synthApi.timePosition = Math.max(0, target);
            return true;
        };
        return { align };
    };
    const createTransportController = (deps) => {
        const { api, synthApi, canUseBacking, schedule } = deps;
        const usesNativeBacking = Boolean(deps.usesNativeBacking);
        const reportState = deps.reportState || (() => {});
        const playerIsPlaying = (player) => (
            player.playerState === alphaTab.synth.PlayerState.Playing
        );
        const alignBacking = deps.alignBacking || (() => {
            synthApi.timePosition = api.timePosition;
        });
        const setBackingAudible = deps.setBackingAudible || (() => {});
        const resumeBacking = deps.resumeBacking || (() => false);
        const pauseBacking = deps.pauseBacking || (() => false);
        let wantsPlayback = false;
        let backingPriming = false;
        let backingStarted = false;
        let scoreAdvanced = false;
        let playbackAnchorTime = 0;
        let latestScoreTime = 0;
        let pauseGeneration = 0;
        let resetMainBeforePlay = false;
        const resetBackingPriming = () => {
            backingPriming = false;
            backingStarted = false;
            scoreAdvanced = false;
            setBackingAudible(true);
        };
        const finishBackingPriming = () => {
            if (!wantsPlayback || !backingPriming || !backingStarted || !scoreAdvanced) return false;
            backingPriming = false;
            alignBacking(latestScoreTime);
            setBackingAudible(true);
            return true;
        };
        const pauseNow = () => {
            api.pause();
            synthApi.pause();
            pauseBacking();
        };
        const pause = (manual = false) => {
            resetMainBeforePlay = resetMainBeforePlay || manual;
            wantsPlayback = false;
            api.player?.output?.riffloopSetPlaybackAllowed?.(false);
            deps.cancelCountIn?.();
            resetBackingPriming();
            const generation = ++pauseGeneration;
            pauseNow();
            reportState(false, false);
            const pauseAgain = () => {
                if (!wantsPlayback && generation === pauseGeneration) pauseNow();
            };
            schedule(pauseAgain, 80);
            schedule(pauseAgain, 240);
        };
        const play = (skipCountIn = false) => {
            // Count-in shares this output's gain node, so reopen it before clicks.
            api.player?.output?.riffloopSetPlaybackAllowed?.(true);
            if (!skipCountIn && deps.startCountIn?.(() => play(true))) {
                wantsPlayback = true;
                pauseGeneration += 1;
                reportState(true, false);
                return true;
            }
            const tick = Number(api.tickPosition);
            const start = deps.alignStart?.(tick) ?? tick;
            if (resetMainBeforePlay) {
                // WebAudio drops buffered samples on pause. A count-in interrupted
                // by the user must not keep waiting for those discarded samples.
                api.stop();
                if (Number.isFinite(start)) api.tickPosition = start;
                resetMainBeforePlay = false;
            } else if (Number.isFinite(start) && start !== tick) {
                api.tickPosition = start;
            }
            wantsPlayback = true;
            pauseGeneration += 1;
            playbackAnchorTime = Number(api.timePosition) || 0;
            latestScoreTime = playbackAnchorTime;
            backingPriming = canUseBacking();
            backingStarted = false;
            scoreAdvanced = false;
            if (backingPriming) {
                alignBacking(playbackAnchorTime);
                setBackingAudible(false);
                if (usesNativeBacking) {
                    backingStarted = true;
                } else {
                    synthApi.play();
                    // alphaTab can remain in Playing while its HTMLMediaElement stays
                    // paused after the first pause on iOS WKWebView. Nudge only that
                    // stale media state; ordinary starts are already unpaused here.
                    resumeBacking();
                }
            }
            const accepted = api.play();
            if (accepted === false) {
                pause();
                return false;
            }
            reportState(true, false);
            return true;
        };
        const startDeferredBacking = (scoreTime) => {
            const target = Number(scoreTime);
            if (
                !wantsPlayback
                || !backingPriming
                || !canUseBacking()
                || !Number.isFinite(target)
                || target <= playbackAnchorTime + 0.5
            ) return false;
            scoreAdvanced = true;
            latestScoreTime = target;
            if (playerIsPlaying(synthApi)) backingStarted = true;
            return finishBackingPriming();
        };
        const markBackingStarted = (scoreTime) => {
            if (!wantsPlayback || !backingPriming || !canUseBacking()) return false;
            backingStarted = true;
            const target = Number(scoreTime);
            if (scoreAdvanced && Number.isFinite(target)) latestScoreTime = target;
            return finishBackingPriming();
        };
        const toggle = () => {
            // Cached worker state can still be Playing after a completed user tap.
            if (wantsPlayback) pause(true);
            else play();
        };
        const stop = () => {
            resetMainBeforePlay = false;
            wantsPlayback = false;
            api.player?.output?.riffloopSetPlaybackAllowed?.(false);
            deps.cancelCountIn?.();
            resetBackingPriming();
            pauseGeneration += 1;
            api.stop();
            synthApi.stop();
            pauseBacking();
            reportState(false, true);
        };
        const markStopped = () => {
            wantsPlayback = false;
            deps.cancelCountIn?.();
            resetBackingPriming();
            pauseGeneration += 1;
            reportState(false, true);
        };
        const applyBackingOutput = () => setBackingAudible(!backingPriming);
        const isPlayingIntent = () => wantsPlayback;
        return {
            play,
            pause,
            toggle,
            stop,
            markStopped,
            startDeferredBacking,
            markBackingStarted,
            applyBackingOutput,
            reportCurrentState: () => reportState(wantsPlayback, false),
            isPlayingIntent
        };
    };
    const backingAligner = createBackingAligner({
        synthApi,
        canUseBacking
    });
    let nativeOutputLatency = 0;
    const configureAudioOutput = () => window.RiffLoopAudio.install(api.player?.output, {
        nativeLatency: () => nativeOutputLatency,
        report: details => post("reproductionAudio", details)
    });
    let fallbackCountInContext;
    const countIn = window.RiffLoopCountIn.create({
        makeContext: () => {
            // Native toolbar taps do not unlock a separate WebAudio context on iPad.
            // Use the synth output's already activated audio clock without playing the score.
            configureAudioOutput();
            const output = api.player?.output;
            output?.activate();
            const context = output?.context || synthApi.player?.output?.context
                || (fallbackCountInContext ||= new (window.AudioContext || window.webkitAudioContext)());
            postBackingDiagnostic("count-in-context", null, { state: context.state, shared: context === output?.context });
            return context;
        },
        destination: context => api.player?.output?.riffloopDestination || context.destination,
        onInterrupted: () => { rangeCountInRestarter.cancel(); transport.pause(true); },
        settings: () => {
            let bar = api.score?.masterBars?.[0];
            for (const candidate of api.score?.masterBars || []) {
                const tick = api.tickCache?.getMasterBar(candidate);
                if (tick && api.tickPosition >= tick.start && api.tickPosition < tick.end) { bar = candidate; break; }
            }
            return { volume: countInMasterVolume, accents: countInAccents,
                beats: bar?.timeSignatureNumerator || 4, unit: bar?.timeSignatureDenominator || 4,
                bpm: (bar?.tempoAutomations?.[0]?.value || api.score?.tempo || 120) * (api.playbackSpeed || 1) };
        },
        onError: error => { transport.pause(true); post("error", { message: "预备拍播放失败：" + errorMessage(error) }); }
    });
    let playbackProgressAt = 0;
    const transport = createTransportController({
        alignStart: tick => {
            if (!(metronomeMasterVolume > 0)) return tick;
            const range = rangeLoopingEnabled ? committedRange : null;
            const start = requestedSeek?.position ?? tick;
            if (requestedSeek?.user) return start;
            if (range && Math.abs(start - range.startTick) <= 2) return range.startTick;
            return snappedStartTick(start, api.tickCache?.masterBars, api.playbackSpeed,
                metronomeSubdivisionFactor, range);
        },
        startCountIn: action => countIn.start(action),
        cancelCountIn: () => countIn.cancel(),
        api,
        synthApi,
        canUseBacking,
        usesNativeBacking,
        alignBacking: (scoreTime = api.timePosition) => backingAligner.align(scoreTime),
        resumeBacking: resumeBackingMedia,
        pauseBacking: pauseBackingMedia,
        setBackingAudible: (audible) => {
            if (canUseBacking()) {
                synthApi.masterVolume = !usesNativeBacking && audible && backingEnabled
                    ? backingVolume
                    : 0;
            }
        },
        schedule: window.setTimeout.bind(window),
        reportState: (playing, stopped) => {
            // The worker's Playing receipt can arrive after the next watchdog tick.
            // Start the grace period when score playback is requested after count-in.
            if (playing && !countIn.active) playbackProgressAt = performance.now();
            post("playerStateChanged", {
                state: playing && !countIn.active ? 1 : 0,
                scorePlaying: playing && !countIn.active && api.playerState === alphaTab.synth.PlayerState.Playing,
                transitioning: loopTransitioning || countIn.active,
                stopped
            });
        }
    });
    const isPlaybackReady = (state) => state.hasLoaded
        && state.mainReady
        && (!state.hasBacking || state.synthReady);
    const resetPlaybackReadiness = () => {
        scoreHasLoaded = false;
        didNotifyPlayerReady = false;
        mainPlayerReadyForScore = false;
        backingPlayerReadyForScore = false;
    };
    const notifyPlayerReady = () => {
        if (didNotifyPlayerReady || !isPlaybackReady({
            hasLoaded: scoreHasLoaded,
            hasBacking: !usesNativeBacking && canUseBacking(),
            mainReady: mainPlayerReadyForScore && Boolean(api.isReadyForPlayback),
            synthReady: backingPlayerReadyForScore && Boolean(synthApi.isReadyForPlayback)
        })) return;
        didNotifyPlayerReady = true;
        post("playerReady");
    };
    const applyLoopMode = () => {
        const useRange = rangeLoopingEnabled && committedRange;
        const range = useRange ? {
            startTick: committedRange.startTick,
            endTick: committedRange.endTick
        } : null;
        api.playbackRange = range;
        synthApi.playbackRange = range ? { ...range } : null;
        api.isLooping = Boolean((useRange && !loopCountInEnabled) || wholeSongLoopingEnabled);
        synthApi.isLooping = Boolean((useRange && !loopCountInEnabled) || wholeSongLoopingEnabled);
    };
    const loopScrollPlan = (rangeTop, rangeBottom, viewportHeight) => {
        const rangeHeight = Math.max(0, Number(rangeBottom) - Number(rangeTop));
        const visibleHeight = Math.max(0, Number(viewportHeight));
        if (rangeHeight <= Math.max(0, visibleHeight - 64)) {
            return {
                mode: "locked",
                targetTop: Math.max(0, Math.round(Number(rangeTop) - (visibleHeight - rangeHeight) / 2))
            };
        }
        return { mode: "smooth", targetTop: null };
    };
    const scoreFollow = RiffLoopFollow.createScoreFollow({
        viewport: viewportElement,
        isPlaying: () => transport.isPlayingIntent()
    });
    const boundsForTick = tick => {
        for (const bar of api.score?.masterBars || []) {
            const range = api.tickCache?.getMasterBar(bar);
            if (range && tick >= range.start && tick < range.end) {
                return api.renderer?.boundsLookup?.findMasterBarByIndex(bar.index)?.realBounds;
            }
        }
        return null;
    };
    const loopTargetTop = () => {
        if (!rangeLoopingEnabled || !committedRange) return null;
        const lookup = api.renderer?.boundsLookup;
        const first = lookup?.findMasterBarByIndex(committedRange.firstBar)?.realBounds;
        const last = lookup?.findMasterBarByIndex(committedRange.lastBar)?.realBounds;
        return first && last
            ? loopScrollPlan(first.y, last.y + last.h, viewportElement.clientHeight).targetTop
            : null;
    };
    const applyRangeScrollPolicy = () => {
        const top = loopTargetTop();
        if (top !== null) scoreFollow.move(top);
    };
    const revealLoopTick = tick => {
        scoreFollow.follow(boundsForTick(tick), loopTargetTop());
    };
    const restoreScoreScrollPolicy = () => scoreFollow.reset();
    let requestedSeek = null;
    // AlphaSynth reports floor(elapsed ticks) + 1. Do not save that extra
    // tick back into the bookmark on every reopen of a paused score.
    const bookmarkTick = position => {
        if (!position.isSeek) requestedSeek = null;
        return requestedSeek && Math.abs(position.currentTick - requestedSeek.position) <= 1
            ? requestedSeek.position : position.currentTick;
    };
    let pendingPausedSeek = null;
    const seekBoth = (tick, options = {}) => {
        const position = Number(tick);
        requestedSeek = { position, user: options.user };
        globalThis.riffloopSyncMonitor?.transition("seek_requested", { tick: position });
        // alphaTab snaps to its last beat when the asynchronous Paused receipt
        // arrives. Preserve an explicit seek issued before that receipt.
        pendingPausedSeek = !transport.isPlayingIntent()
            && api.playerState === alphaTab.synth.PlayerState.Playing
            ? { position, options } : null;
        // Set the visual policy before alphaTab emits seek/position callbacks.
        if (options.user) scoreFollow.select(boundsForTick(position));
        api.tickPosition = position;
        synthApi.tickPosition = position;
        refreshPendingRangeHighlight();
        if (options.reveal === false || options.user) return;
        const bounds = boundsForTick(position);
        if (bounds) scoreFollow.move(loopTargetTop() ?? Math.max(0,
            bounds.y + bounds.h / 2 - viewportElement.clientHeight / 2));
    };
    const stopTick = () => rangeLoopingEnabled && committedRange ? committedRange.startTick : 0;
    let rangeCompletionAwaitingReset = false;
    const completeCommittedRangeLoop = () => {
        if (!rangeLoopingEnabled || !committedRange || rangeCompletionAwaitingReset) return false;
        globalThis.riffloopSyncMonitor?.transition("range_loop_completed");
        rangeCompletionAwaitingReset = true;
        post("rangeLoopCompleted");
        return true;
    };
    const handleCommittedRangeCompletion = () => {
        if (!completeCommittedRangeLoop()) return false;
        if (loopCountInEnabled) {
            rangeCountInRestarter.prepare(committedRange.startTick);
        } else {
            seekBoth(committedRange.startTick, { reveal: false });
        }
        return true;
    };
    const enforceCommittedRange = (position) => {
        if (!rangeLoopingEnabled || !committedRange) {
            rangeCompletionAwaitingReset = false;
            return false;
        }
        if (rangeCompletionAwaitingReset) {
            if (
                position.isSeek
                && Number(position.currentTick) <= committedRange.startTick + 1
            ) rangeCompletionAwaitingReset = false;
            return false;
        }
        if (
            !transport.isPlayingIntent()
            || position.isSeek
            || Number(position.currentTick) < committedRange.endTick
        ) return false;
        return handleCommittedRangeCompletion();
    };
    const createRangeCountInRestarter = (deps) => {
        const { transport, seekBoth, schedule, isPaused } = deps;
        let generation = 0;
        let phase = "idle";
        let resumeRequested = false;
        let targetTick = null;
        const cancel = () => {
            deps.onTransition?.(false);
            generation += 1;
            phase = "idle";
            resumeRequested = false;
            targetTick = null;
        };
        const scheduleRestartIfReady = () => {
            if (phase !== "waitingForResume" || !resumeRequested) return false;
            phase = "scheduled";
            const restartGeneration = generation;
            schedule(() => {
                if (
                    restartGeneration !== generation
                    || phase !== "scheduled"
                ) return;
                phase = "idle";
                resumeRequested = false;
                targetTick = null;
                transport.play();
                deps.onTransition?.(false);
            }, 0);
            return true;
        };
        const handlePlayerState = (state) => {
            if (phase !== "waitingForPause" || !isPaused(state)) return false;
            phase = "waitingForSeek";
            seekBoth(targetTick, { reveal: true });
            return true;
        };
        const handlePlayerPosition = (position) => {
            const currentTick = Number(position?.currentTick);
            if (
                phase !== "waitingForSeek"
                || !position?.isSeek
                || !Number.isFinite(currentTick)
                || Math.abs(currentTick - targetTick) > 2
            ) return false;
            phase = "waitingForResume";
            scheduleRestartIfReady();
            return true;
        };
        const prepare = (tick) => {
            const target = Number(tick);
            if (!Number.isFinite(target)) return false;
            generation += 1;
            phase = "waitingForPause";
            deps.onTransition?.(true);
            resumeRequested = false;
            targetTick = target;
            transport.pause();
            handlePlayerState();
            return true;
        };
        const resume = () => {
            if (phase === "idle" || phase === "scheduled") return false;
            resumeRequested = true;
            return scheduleRestartIfReady();
        };
        return { prepare, resume, cancel, handlePlayerState, handlePlayerPosition };
    };
    const scheduleAfterCursorPaint = (action) => {
        window.requestAnimationFrame(() => {
            window.requestAnimationFrame(action);
        });
    };
    const rangeCountInRestarter = createRangeCountInRestarter({
        onTransition: active => { loopTransitioning = active; },
        transport,
        seekBoth,
        schedule: scheduleAfterCursorPaint,
        isPaused: (state) => (
            state?.state === alphaTab.synth.PlayerState.Paused
            || api.playerState === alphaTab.synth.PlayerState.Paused
        )
    });
    const cancelRangeTransition = () => {
        const transitioning = loopTransitioning || countIn.active;
        rangeCountInRestarter.cancel();
        // A cancelled A/B handshake may already have paused the players.
        // Publish a settled pause and cancel clicks; only an explicit Play resumes.
        if (transitioning) transport.pause(true);
    };
    const playPauseBoth = (startOnly = false) => {
        const transitioning = loopTransitioning || countIn.active;
        if (startOnly && (transport.isPlayingIntent() || transitioning)) {
            transport.reportCurrentState();
            return true;
        }
        rangeCountInRestarter.cancel();
        if (transitioning) { transport.pause(true); return; }
        if (!transport.isPlayingIntent()) scoreFollow.reset();
        if (startOnly) return transport.play();
        transport.toggle();
    };

    const trackPayload = (track) => ({
        index: track.index,
        name: track.name || `轨道 ${track.index + 1}`,
        shortName: track.shortName || "",
        volume: track.playbackInfo?.volume ?? 16,
        isMute: track.playbackInfo?.isMute ?? false,
        isSolo: track.playbackInfo?.isSolo ?? false,
        canChangeTimbre: window.RiffLoopTimbre.canChange(api.score, track.index)
    });

    const barPayload = (index) => {
        if (!api.score || index < 0 || index >= api.score.masterBars.length) {
            return null;
        }

        const masterBar = api.score.masterBars[index];
        const tickLookup = api.tickCache?.getMasterBar(masterBar);
        const startTick = tickLookup?.start ?? masterBar.start;
        const endTick = tickLookup?.end ?? startTick + masterBar.calculateDuration();
        return { index, startTick, endTick };
    };

    api.error.on((error) => post("error", { message: errorMessage(error) }));
    synthApi.error.on((error) => post("error", {
        message: `内嵌伴奏加载失败：${errorMessage(error)}`
    }));
    api.scoreLoaded.on((score) => {
        scoreHasLoaded = true;
        api.settings.notation.rhythmHeight = window.RiffLoopLayout.rhythmHeight(score.tracks);
        api.updateSettings();
        synthOutput.reset(score.tracks);
        const scoreTempos = score.masterBars
            .flatMap((bar) => Array.from(bar.tempoAutomations || []))
            .map((automation) => Number(automation.value))
            .filter((tempo) => Number.isFinite(tempo) && tempo > 0);
        const initialBpm = Number(score.tempo) || 120;
        if (soundFontBytes) {
            api.loadSoundFont(soundFontBytes.slice(), false);
        }
        if (usesNativeBacking) {
            const payload = nativeBackingPayload(score);
            if (payload?.byteLength) {
                const revision = ++backingRevision;
                backingTransfer = { id: scoreLoadID, revision, bytes: score.backingTrack.rawAudioFile };
                post("backingStream", { ...payload, revision });
            } else if (payload) post("backingAudioLoaded", payload);
        }
        post("scoreLoaded", {
            title: score.title || "未命名乐谱",
            artist: score.artist || "",
            bars: score.masterBars.length,
            hasBackingTrack: Boolean(score.backingTrack),
            tracks: score.tracks.map(trackPayload),
            beatsPerMeasure: score.masterBars[0]?.timeSignatureNumerator || 4,
            beatUnit: score.masterBars[0]?.timeSignatureDenominator || 4,
            initialBpm,
            hasTempoChanges: scoreTempos.some((tempo) => Math.abs(tempo - initialBpm) > 0.001)
        });
        notifyPlayerReady();
    });
    const drawTiedTabDestinations = () => {
        let layer = document.getElementById("tie-labels");
        if (!layer) {
            layer = document.createElement("div");
            layer.id = "tie-labels";
            scoreElement.appendChild(layer);
        }
        layer.replaceChildren();
        const lookup = api.renderer?.boundsLookup;
        if (!lookup) return;
        const seen = new Set();
        for (const track of api.tracks || []) {
            for (const staff of track.staves || []) {
                if (!staff.showTablature) continue;
                for (const bar of staff.bars || []) {
                    for (const voice of bar.voices || []) {
                        for (const beat of voice.beats || []) {
                            for (const note of beat.notes || []) {
                                const origin = note.tieOrigin;
                                if (!origin || !note.isTieDestination || origin.beat?.voice?.bar !== bar || seen.has(note)) {
                                    continue;
                                }
                                seen.add(note);
                                const noteBounds = (lookup.findBeats(beat) || [])
                                    .flatMap((bounds) => bounds.notes || [])
                                    .filter((bounds) => bounds.note === note && bounds.noteHeadBounds.w <= 0.01)
                                    .sort((left, right) => right.noteHeadBounds.y - left.noteHeadBounds.y)[0];
                                if (!noteBounds) continue;
                                const label = document.createElement("span");
                                label.className = "tie-label";
                                label.textContent = `(${Math.round(origin.fret - (bar.staff?.transpositionPitch || 0))})`;
                                label.style.left = `${noteBounds.noteHeadBounds.x}px`;
                                label.style.top = `${noteBounds.noteHeadBounds.y}px`;
                                label.style.fontSize = `${11 * api.settings.display.scale / 0.82}px`;
                                layer.appendChild(label);
                            }
                        }
                    }
                }
            }
        }
    };
    let zoomAnchor = null;
    api.postRenderFinished.on(() => {
        if (!zoomAnchor) return;
        const anchor = zoomAnchor;
        // Cursor placement is queued for the next animation frame by alphaTab.
        // Restore after it, otherwise that queued scroll overwrites the anchor.
        api.uiFacade.beginInvoke(() => {
            if (zoomAnchor !== anchor) return;
            zoomAnchor = null;
            const bounds = api.renderer?.boundsLookup?.findMasterBarByIndex(anchor.index)?.realBounds;
            if (!bounds) return;
            api.uiFacade.stopScrolling(api.uiFacade.getScrollContainer());
            viewportElement.scrollTop = Math.max(0, bounds.y - anchor.offset);
        });
    });
    api.renderFinished.on((result) => {
        drawTiedTabDestinations();
        refreshPendingRangeHighlight();
        post("renderFinished", {
            width: Number(result.totalWidth || scoreElement.scrollWidth || 0),
            height: Number(result.totalHeight || scoreElement.scrollHeight || 0)
        });
    });
    api.playerReady.on(() => {
        configureAudioOutput();
        // alphaTab restores displayed tracks' score volume on every ready event,
        // including events after Swift has already applied the user's settings.
        synthOutput.restoreVolumes();
        mainPlayerReadyForScore = true;
        notifyPlayerReady();
    });
    synthApi.playerReady.on(() => {
        backingPlayerReadyForScore = true;
        notifyPlayerReady();
    });
    synthApi.playerReady.on(() => postBackingDiagnostic("synth-player-ready"));
    synthApi.scoreLoaded.on((score) => {
        postBackingDiagnostic("synth-score-loaded", undefined, {
            hasBackingTrack: Boolean(score.backingTrack),
            rawAudioBytes: Number(score.backingTrack?.rawAudioFile?.length ?? 0),
            syncPointCount: Number(score.backingTrack?.syncPoints?.length ?? 0),
            usesNativeBacking,
            userAgent: navigator.userAgent
        });
        probeTypedBackingMetadata(score);
    });
    synthApi.playerStateChanged.on((state) => {
        postBackingDiagnostic("synth-player-state", undefined, {
            eventState: Number(state?.state)
        });
        if (
            synthApi.playerState === alphaTab.synth.PlayerState.Playing
            || state?.state === alphaTab.synth.PlayerState.Playing
        ) {
            transport.markBackingStarted(api.timePosition);
        }
    });
    api.playerStateChanged.on(state => {
        globalThis.riffloopSyncMonitor?.transition("player_state", { state: state.state });
        if (state.state === 1) playbackProgressAt = performance.now();
        if (state.state !== alphaTab.synth.PlayerState.Paused || !pendingPausedSeek) return;
        const { position, options } = pendingPausedSeek;
        pendingPausedSeek = null;
        seekBoth(position, options);
    });
    window.setInterval(() => {
        if (!transport.isPlayingIntent() || countIn.active || loopTransitioning) return;
        if (performance.now() - playbackProgressAt < 3500) return;
        const output = api.player?.output;
        post("reproductionError", { type: "playback_stalled", tick: api.tickPosition,
            audioState: output?.context?.state, audioTime: output?.context?.currentTime });
        rangeCountInRestarter.cancel();
        transport.pause(true);
        post("error", { message: "音频播放未能继续，已暂停；请重新点击播放。" });
    }, 500);
    document.addEventListener("playing", (event) => {
        if (event.target !== backingMediaElement()) return;
        transport.markBackingStarted(api.timePosition);
    }, true);
    let syncFrameRequest = null, syncFrameRequestedAt = 0, syncFrameDelay = null;
    let syncWasPlaying = false;
    const captureSyncSample = () => {
        try {
            const playing = transport.isPlayingIntent();
            const visible = document.visibilityState === "visible";
            const rectangle = selector => {
                const element = scoreElement.querySelector(selector);
                if (!element) return null;
                const rect = element.getBoundingClientRect();
                return { x: rect.x, y: rect.y, width: rect.width, height: rect.height };
            };
            return syncMonitor.sample({
                audio: api.player?.output?.riffloopAudioSnapshot?.(), playing, visible,
                transitioning: countIn.active || loopTransitioning,
                frameDelayMilliseconds: syncFrameRequest === null ? syncFrameDelay
                    : performance.now() - syncFrameRequestedAt,
                visual: visible ? { beatCursor: rectangle(".at-cursor-beat"),
                    barCursor: rectangle(".at-cursor-bar"), scrollTop: viewportElement.scrollTop,
                    width: viewportElement.clientWidth, height: viewportElement.clientHeight } : null
            });
        } catch { /* A diagnostic sample must never affect playback. */ }
    };
    window.setInterval(() => {
        const playing = transport.isPlayingIntent();
        if (playing || syncWasPlaying) captureSyncSample();
        syncWasPlaying = playing;
        if (playing && document.visibilityState === "visible") {
            if (syncFrameRequest === null) {
                syncFrameRequestedAt = performance.now();
                syncFrameRequest = window.requestAnimationFrame(() => {
                    syncFrameDelay = performance.now() - syncFrameRequestedAt;
                    syncFrameRequest = null;
                });
            }
        } else {
            if (syncFrameRequest !== null) window.cancelAnimationFrame(syncFrameRequest);
            syncFrameRequest = null;
            syncFrameDelay = null;
        }
    }, 1000);
    document.addEventListener("visibilitychange", () => {
        syncMonitor.transition("visibility", { state: document.visibilityState });
        captureSyncSample();
    });
    api.playerPositionChanged.on((position) => {
        const savedTick = bookmarkTick(position);
        syncMonitor.observePosition(position);
        if (!position.isSeek) playbackProgressAt = performance.now();
        if (!position.isSeek) transport.startDeferredBacking(position.currentTime);
        rangeCountInRestarter.handlePlayerPosition(position);
        // alphaTab's native range can be lost when its internal player is rebuilt.
        // Keep the visible synth and embedded backing transport inside the committed range.
        if (enforceCommittedRange(position)) return;
        revealLoopTick(Number(position.currentTick));
        const now = performance.now();
        if (!position.isSeek && now - lastPositionPostTime < POSITION_POST_INTERVAL_MILLISECONDS) return;
        lastPositionPostTime = now;
        post("positionChanged", {
            currentTime: position.currentTime,
            totalTime: position.endTime,
            currentTick: savedTick,
            endTick: position.endTick,
            isSeek: Boolean(position.isSeek),
            originalTempo: Number(position.originalTempo),
            modifiedTempo: Number(position.modifiedTempo)
        });
    });
    api.playerFinished.on(() => {
        if (rangeLoopingEnabled && committedRange && transport.isPlayingIntent()) {
            handleCommittedRangeCompletion();
            return;
        }
        if (api.isLooping || rangeLoopingEnabled || wholeSongLoopingEnabled) return;
        transport.markStopped();
        post("playerFinished");
    });
    const playbackRangeTrack = () => api.tracks?.[0] || api.score?.tracks?.[0];
    const playbackRangeBeats = (index) => playbackRangeTrack()
        ?.staves?.[0]
        ?.bars?.[index]
        ?.voices?.[0]
        ?.beats || [];
    const firstBeatInBar = (index) => {
        const beats = playbackRangeBeats(index);
        return beats[0] || null;
    };

    const lastBeatInBar = (index) => {
        const beats = playbackRangeBeats(index);
        return beats[beats.length - 1] || null;
    };

    const beatTickRange = (beat) => {
        const startTick = Number(api.tickCache?.getBeatStart(beat) ?? beat.absolutePlaybackStart);
        const duration = Math.max(1, Number(beat.playbackDuration || beat.displayDuration || 0));
        return { startTick, endTick: startTick + duration };
    };

    const closestRangeBeat = (barIndex, tick, useEnd) => {
        let closest = null;
        let closestDistance = Number.POSITIVE_INFINITY;
        for (const beat of playbackRangeBeats(barIndex)) {
            const range = beatTickRange(beat);
            const value = useEnd ? range.endTick : range.startTick;
            const distance = Math.abs(value - Number(tick));
            if (distance < closestDistance) {
                closest = beat;
                closestDistance = distance;
            }
        }
        return closest;
    };

    const refreshPendingRangeHighlight = () => {
        if (!pendingRangeHighlight) return;
        const startBeat = closestRangeBeat(
            pendingRangeHighlight.firstBar,
            pendingRangeHighlight.startTick,
            false
        ) || firstBeatInBar(pendingRangeHighlight.firstBar);
        const endBeat = closestRangeBeat(
            pendingRangeHighlight.lastBar,
            pendingRangeHighlight.endTick,
            true
        ) || lastBeatInBar(pendingRangeHighlight.lastBar);
        if (!startBeat || !endBeat) return;
        try {
            api.highlightPlaybackRange(startBeat, endBeat);
        } catch {
            // Bounds can be unavailable during the frame that replaces a rendered track.
            api.clearPlaybackRangeHighlight();
        }
    };
    api.playerStateChanged.on((state) => {
        refreshPendingRangeHighlight();
        rangeCountInRestarter.handlePlayerState(state);
        post("playerStateChanged", {
            state: transport.isPlayingIntent() && !countIn.active ? 1 : 0,
            scorePlaying: transport.isPlayingIntent() && !countIn.active && state.state === alphaTab.synth.PlayerState.Playing,
            transitioning: loopTransitioning || countIn.active,
            stopped: Boolean(state.stopped) && !transport.isPlayingIntent()
        });
    });

    const hitScorePosition = (clientX, clientY) => {
        const lookup = api.renderer?.boundsLookup;
        if (!lookup || !api.score?.masterBars?.length) return null;
        const rect = scoreElement.getBoundingClientRect();
        const x = clientX - rect.left;
        const y = clientY - rect.top;
        const beat = lookup.getBeatAtPos(x, y);
        const beatIndex = beat?.voice?.bar?.masterBar?.index;
        if (Number.isInteger(beatIndex)) {
            const bar = barPayload(beatIndex);
            if (!bar) return null;
            const beatTick = Number(api.tickCache?.getBeatStart(beat) ?? beat.absolutePlaybackStart);
            const beatDuration = Math.max(1, Number(beat.playbackDuration || beat.displayDuration || 0));
            return {
                bar,
                seekTick: Number.isFinite(beatTick) ? beatTick : bar.startTick,
                seekEndTick: Number.isFinite(beatTick) ? beatTick + beatDuration : bar.endTick
            };
        }

        let nearest = null;
        let nearestDistance = Number.POSITIVE_INFINITY;
        for (let index = 0; index < api.score.masterBars.length; index += 1) {
            const bounds = lookup.findMasterBarByIndex(index)?.realBounds;
            if (!bounds) continue;
            const dx = x < bounds.x ? bounds.x - x : (x > bounds.x + bounds.w ? x - bounds.x - bounds.w : 0);
            const dy = y < bounds.y ? bounds.y - y : (y > bounds.y + bounds.h ? y - bounds.y - bounds.h : 0);
            const distance = dx * dx + dy * dy;
            if (distance < nearestDistance) {
                nearestDistance = distance;
                nearest = barPayload(index);
            }
        }
        return nearest ? {
            bar: nearest,
            seekTick: nearest.startTick,
            seekEndTick: nearest.endTick
        } : null;
    };

    const createPointerSelection = (deps) => {
        const DRAG_SLOP_PIXELS = 8;
        const EDGE_SCROLL_ZONE_PIXELS = 64;
        const EDGE_SCROLL_STEP_PIXELS = 12;

        const { element, viewport, hitScorePosition, post, scheduleLongPress, cancelLongPress } = deps;
        const bridgeHitPayload = (hit) => ({
            ...hit.bar,
            seekTick: hit.seekTick,
            seekEndTick: hit.seekEndTick
        });
        let pointer = null;
        let longPressTimer = null;

        const clearLongPress = () => {
            if (longPressTimer !== null) {
                cancelLongPress(longPressTimer);
                longPressTimer = null;
            }
        };
        const startSelection = () => {
            if (!pointer || pointer.mode !== "pending") return;
            longPressTimer = null;
            pointer.mode = "select";
            element.classList.remove("range-press-pending");
            element.classList.add("range-selecting");
            post("pointerDown", bridgeHitPayload(pointer.hit));
        };
        const recognizeElapsedPress = (event) => {
            if (pointer?.mode !== "pending" || !Number.isFinite(pointer.pressedAt)
                || pointer.pressedAt < 0 || !Number.isFinite(event.timeStamp)
                || event.timeStamp - pointer.pressedAt < LONG_PRESS_MILLISECONDS) return;
            // Input can arrive before an overdue timer on a busy WebKit thread.
            // Use the event's occurrence time, not its delivery time, so an
            // early scroll never becomes a long press merely because JS was busy.
            clearLongPress();
            startSelection();
        };
        const clearInteractionFeedback = () => {
            element.classList.remove("range-press-pending", "range-selecting");
        };
        const cancel = () => {
            const wasSelecting = pointer?.mode === "select";
            clearLongPress();
            pointer = null;
            clearInteractionFeedback();
            // Also retire a selection whose start is still queued on the native bridge.
            if (wasSelecting) post("pointerCancel");
        };
        const scrollToward = (clientY) => {
            const rect = viewport.getBoundingClientRect();
            const topDistance = clientY - rect.top;
            const bottomDistance = rect.bottom - clientY;
            if (topDistance < EDGE_SCROLL_ZONE_PIXELS) {
                const strength = 1 - topDistance / EDGE_SCROLL_ZONE_PIXELS;
                viewport.scrollBy(0, -(EDGE_SCROLL_STEP_PIXELS * strength + 1));
            } else if (bottomDistance < EDGE_SCROLL_ZONE_PIXELS) {
                const strength = 1 - bottomDistance / EDGE_SCROLL_ZONE_PIXELS;
                viewport.scrollBy(0, EDGE_SCROLL_STEP_PIXELS * strength + 1);
            }
        };

        return {
            cancel,
            pointerDown(event) {
                if (!event.isPrimary) return;
                const hit = hitScorePosition(event.clientX, event.clientY);
                if (!hit) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                element.setPointerCapture(event.pointerId);
                pointer = {
                    id: event.pointerId,
                    startX: event.clientX,
                    startY: event.clientY,
                    previousX: event.clientX,
                    previousY: event.clientY,
                    pressedAt: event.timeStamp,
                    hit,
                    mode: "pending"
                };
                const rect = element.getBoundingClientRect();
                element.style.setProperty("--range-press-x", `${event.clientX - rect.left}px`);
                element.style.setProperty("--range-press-y", `${event.clientY - rect.top}px`);
                element.classList.add("range-press-pending");
                longPressTimer = scheduleLongPress(startSelection);
            },
            pointerMove(event) {
                if (!pointer || pointer.id !== event.pointerId) return;
                if (pointer.mode === "pending") {
                    // Preserve an early movement even when the browser batches
                    // it with a later sample beyond the long-press threshold.
                    const samples = typeof event.getCoalescedEvents === "function"
                        ? event.getCoalescedEvents() : [];
                    for (const sample of [...samples, event]) {
                        if (pointer.mode !== "pending") break;
                        recognizeElapsedPress(sample);
                        if (pointer.mode === "pending" && Math.hypot(
                            sample.clientX - pointer.startX, sample.clientY - pointer.startY
                        ) > DRAG_SLOP_PIXELS) {
                            clearLongPress();
                            pointer.mode = "scroll";
                            clearInteractionFeedback();
                        }
                    }
                }
                if (pointer.mode === "scroll") {
                    deps.onBrowse?.();
                    viewport.scrollBy(pointer.previousX - event.clientX, pointer.previousY - event.clientY);
                    pointer.previousX = event.clientX;
                    pointer.previousY = event.clientY;
                    return;
                }
                if (pointer.mode === "select") {
                    event.preventDefault();
                    const hit = hitScorePosition(event.clientX, event.clientY);
                    if (hit && hit.seekTick !== pointer.hit.seekTick) {
                        pointer.hit = hit;
                        post("pointerMove", bridgeHitPayload(hit));
                    }
                    scrollToward(event.clientY);
                }
            },
            pointerUp(event) {
                if (!pointer || pointer.id !== event.pointerId) return;
                event.preventDefault();
                event.stopImmediatePropagation();
                recognizeElapsedPress(event);
                clearLongPress();
                const mode = pointer.mode;
                const lastHit = pointer.hit;
                pointer = null;
                clearInteractionFeedback();
                if (mode === "select") {
                    post("pointerMove", bridgeHitPayload(lastHit));
                    post("pointerUp");
                    return;
                }
                if (mode === "pending") {
                    const hit = hitScorePosition(event.clientX, event.clientY) || lastHit;
                    if (hit) post("barHit", bridgeHitPayload(hit));
                }
            },
            pointerCancel(event) {
                if (!pointer || pointer.id !== event.pointerId) return;
                cancel();
            }
        };
    };

    const pointerSelection = createPointerSelection({
        element: scoreElement,
        viewport: document.getElementById("viewport"),
        hitScorePosition,
        post,
        scheduleLongPress: (callback) => setTimeout(callback, LONG_PRESS_MILLISECONDS),
        cancelLongPress: clearTimeout,
        onBrowse: () => scoreFollow.browse()
    });

    viewportElement.addEventListener("pointerdown", () => scoreFollow.interact(), true);
    viewportElement.addEventListener("pointerup", () => scoreFollow.release(), true);
    viewportElement.addEventListener("pointercancel", () => scoreFollow.release(), true);
    viewportElement.addEventListener("wheel", () => {
        scoreFollow.browse(); scoreFollow.release();
    }, { passive: true });

    scoreElement.addEventListener("pointerdown", (event) => pointerSelection.pointerDown(event), true);
    scoreElement.addEventListener("pointermove", (event) => pointerSelection.pointerMove(event), true);
    scoreElement.addEventListener("pointerup", (event) => pointerSelection.pointerUp(event), true);
    scoreElement.addEventListener("pointercancel", (event) => pointerSelection.pointerCancel(event), true);

    const decodeBase64 = (base64) => {
        if (typeof Uint8Array.fromBase64 === "function") return Uint8Array.fromBase64(base64);
        const binary = atob(base64);
        const bytes = new Uint8Array(binary.length);
        for (let index = 0; index < binary.length; index += 1) {
            bytes[index] = binary.charCodeAt(index);
        }
        return bytes;
    };

    window.riffloop = {
        setViewportInsets(top, bottom) {
            document.documentElement.style.setProperty("--safe-top", `${Math.max(0, Number(top) || 0)}px`);
            document.documentElement.style.setProperty("--safe-bottom", `${Math.max(0, Number(bottom) || 0)}px`);
            window.requestAnimationFrame(() => revealLoopTick(Number(api.tickPosition)));
        },
        loadSoundFont(base64) {
            try {
                soundFontBytes = decodeBase64(base64);
                if (api.score) {
                    api.loadSoundFont(soundFontBytes.slice(), false);
                }
            } catch (error) {
                post("error", { message: `音色加载失败：${errorMessage(error)}` });
            }
        },
        appendScoreChunk(loadID, total, offset, base64) {
            if (offset === 0) incomingScore = { id: loadID, bytes: new Uint8Array(total), offset: 0 };
            const input = incomingScore;
            if (!input || input.id !== loadID || input.offset !== offset || input.bytes.length !== total) return -1;
            const chunk = decodeBase64(base64);
            if (!chunk.length || offset + chunk.length > total) return -1;
            input.bytes.set(chunk, offset);
            input.offset += chunk.length;
            return input.offset;
        },
        finishScoreTransfer(loadID) {
            const input = incomingScore;
            if (!input || input.id !== loadID || input.offset !== input.bytes.length) return false;
            this.loadScore(input.bytes, loadID);
            return true;
        },
        discardScoreTransfer(loadID) {
            if (incomingScore?.id === loadID) incomingScore = null;
        },
        readBackingChunk(loadID, revision, offset, count) {
            const stream = backingTransfer;
            if (stream?.id !== loadID || stream.revision !== revision || count < 1 || offset < 0 ||
                offset + count > stream.bytes.length) return null;
            return bytesToBase64(stream.bytes.subarray(offset, offset + count));
        },
        releaseBacking(loadID, revision) {
            if (backingTransfer?.id === loadID && backingTransfer.revision === revision) backingTransfer = null;
        },
        loadScore(base64, loadID) {
            incomingScore = null;
            backingTransfer = null;
            scoreLoadID = typeof loadID === "string" ? loadID : null;
            playRequestID = null;
            reproductionGeneration += 1;
            pendingPausedSeek = null;
            trackTimbres = preparedTrackTimbres;
            preparedTrackTimbres = [];
            post("reproductionLoad", typeof base64 === "string" ? { base64Characters: base64.length } : { transferredBytes: base64.byteLength });
            try {
                zoomAnchor = null;
                rangeCountInRestarter.cancel();
                transport.pause();
                resetPlaybackReadiness();
                window.riffloopCommittedBars = null;
                pendingRangeHighlight = null;
                committedRange = null;
                api.clearPlaybackRangeHighlight();
                rangeLoopingEnabled = false;
                wholeSongLoopingEnabled = false;
                rangeCompletionAwaitingReset = false;
                restoreScoreScrollPolicy();
                loadedScoreBytes = typeof base64 === "string" ? decodeBase64(base64) : base64;
                api.load(loadedScoreBytes.slice());
                if (!usesNativeBacking) synthApi.load(loadedScoreBytes.slice());
            } catch (error) {
                post("error", { message: `乐谱加载失败：${errorMessage(error)}` });
            }
        },
        setAudioOutputInfo(info) {
            syncMonitor.setOutputInfo(info);
            if (info?.reason === "user_sync_mark") post("reproductionSyncMark", captureSyncSample());
        },
        setOutputLatency(seconds) { nativeOutputLatency = Math.max(0, Math.min(0.5, Number(seconds) || 0)); },
        playPause() { configureAudioOutput(); playPauseBoth(); },
        play(requestID) { playRequestID = requestID; configureAudioOutput(); return playPauseBoth(true); },
        pause() { playRequestID = null; rangeCountInRestarter.cancel(); transport.pause(true); },
        stop() { playRequestID = null; rangeCountInRestarter.cancel(); transport.stop(); seekBoth(stopTick()); },
        seekTick(tick, user = false) { seekBoth(tick, { user }); },
        setPlaybackSpeed(speed) {
            globalThis.riffloopSyncMonitor?.transition("speed_requested", { speed: Number(speed) });
            api.playbackSpeed = Number(speed); synthApi.playbackSpeed = Number(speed);
        },
        setMasterVolume(volume) {
            synthOutput.setMasterVolume(volume);
        },
        setBackingVolume(volume) {
            backingVolume = Number(volume);
            transport.applyBackingOutput();
        },
        setSynthEnabled(enabled) {
            synthOutput.setEnabled(enabled);
        },
        setBackingEnabled(enabled) {
            const wasEnabled = backingEnabled;
            backingEnabled = Boolean(enabled);
            if (canUseBacking()) {
                if (backingEnabled && !wasEnabled) {
                    transport.pause();
                    backingAligner.align(api.timePosition);
                }
                transport.applyBackingOutput();
            }
        },
        setMetronomeVolume(volume) {
            metronomeMasterVolume = Number(volume);
            applyMetronomeVolume();
        },
        prepareMetronomeSubdivision(factor) {
            const value = Number(factor);
            if ([1, 2, 4, 8].includes(value)) metronomeSubdivisionFactor = value;
        },
        setMetronomeSubdivision(factor) {
            const value = Number(factor);
            if (![1, 2, 4, 8].includes(value) || value === metronomeSubdivisionFactor) return;
            metronomeSubdivisionFactor = value;
            applyMetronomeVolume();
            if (loadedScoreBytes) {
                transport.pause();
                resetPlaybackReadiness();
                api.load(loadedScoreBytes.slice());
                if (!usesNativeBacking) synthApi.load(loadedScoreBytes.slice());
            }
        },
        setBeatAccents(accents, reloadPlayer = false) {
            beatAccents = Array.isArray(accents) && accents.length > 0
                ? accents.map(String)
                : ["strong", "normal", "normal", "normal"];
            applyMetronomeVolume();
            if (reloadPlayer && loadedScoreBytes) {
                transport.pause();
                resetPlaybackReadiness();
                api.load(loadedScoreBytes.slice());
                if (!usesNativeBacking) synthApi.load(loadedScoreBytes.slice());
            }
        },
        setCountInAccents(accents) { countInAccents = Array.isArray(accents) ? accents.slice(0, 32) : []; },
        setCountInVolume(volume) {
            const value = Number(volume);
            countInMasterVolume = Number.isFinite(value) ? Math.max(0, value) : 0;
            api.countInVolume = 0; // Count-in uses separately scheduled, editable accented clicks.
            synthApi.countInVolume = 0;
        },
        setLoopCountInEnabled(enabled) {
            const disabling = loopCountInEnabled && !Boolean(enabled);
            loopCountInEnabled = Boolean(enabled);
            if (!loopCountInEnabled) {
                if (disabling) cancelRangeTransition();
                else rangeCountInRestarter.cancel();
            }
            applyLoopMode();
        },
        showTracks(indices) {
            if (!api.score) return;
            const tracks = indices
                .map((index) => api.score.tracks[index])
                .filter(Boolean);
            if (!tracks.length) return;
            const height = window.RiffLoopLayout.rhythmHeight(tracks);
            const sameTracks = tracks.length === api.tracks.length && tracks.every((track, index) => track === api.tracks[index]);
            if (sameTracks && api.settings.notation.rhythmHeight === height) return;
            api.settings.notation.rhythmHeight = height;
            api.updateSettings();
            api.renderTracks(tracks);
        },
        setScoreZoom(value) {
            const scale = 0.82 * window.RiffLoopLayout.zoom(value);
            if (Math.abs(api.settings.display.scale - scale) < 0.0001) return;
            if (!zoomAnchor) {
                for (let index = 0; index < (api.score?.masterBars.length || 0); index++) {
                    const bounds = api.renderer?.boundsLookup?.findMasterBarByIndex(index)?.realBounds;
                    if (bounds && bounds.y + bounds.h > viewportElement.scrollTop + 12) {
                        zoomAnchor = { index, offset: bounds.y - viewportElement.scrollTop };
                        break;
                    }
                }
            }
            api.settings.display.scale = scale;
            api.updateSettings();
            if (api.score) api.render();
        },
        setTrackMute(index, mute) {
            synthOutput.setTrackMute(index, mute);
            const synthTrack = synthApi.score?.tracks[index];
            if (synthTrack) synthApi.changeTrackMute([synthTrack], Boolean(mute));
        },
        setTrackSolo(index, solo) {
            const track = api.score?.tracks[index];
            if (track) api.changeTrackSolo([track], Boolean(solo));
            const synthTrack = synthApi.score?.tracks[index];
            if (synthTrack) synthApi.changeTrackSolo([synthTrack], Boolean(solo));
        },
        setTrackVolume(index, volume) {
            synthOutput.setTrackVolume(index, volume);
            const synthTrack = synthApi.score?.tracks[index];
            if (synthTrack) synthApi.changeTrackVolume([synthTrack], Number(volume));
        },
        prepareTrackTimbres(entries) {
            preparedTrackTimbres = Array.isArray(entries) ? entries.map(entry => entry.slice()) : [];
        },
        setTrackTimbre(index, program) {
            const trackIndex = Number(index);
            const value = Number(program);
            if (!Number.isInteger(trackIndex) || !Number.isInteger(value) ||
                (value !== -1 && (value < 24 || value > 30)) ||
                !window.RiffLoopTimbre.canChange(api.score, trackIndex)) return;
            const previous = trackTimbres.find(entry => entry[0] === trackIndex)?.[1] ?? -1;
            if (previous === value) return;
            trackTimbres = trackTimbres.filter(entry => entry[0] !== trackIndex);
            if (value !== -1) trackTimbres.push([trackIndex, value]);
            rangeCountInRestarter.cancel();
            if (transport.isPlayingIntent()) transport.pause(true);
            const tick = Number(api.tickPosition);
            post("timbreReloadStarted", { tick: Number.isFinite(tick) ? Math.max(0, tick) : 0 });
            didNotifyPlayerReady = false;
            mainPlayerReadyForScore = false;
            api.loadMidiForScore();
        },
        setPlaybackRange(startTick, endTick) {
            api.playbackRange = {
                startTick: Number(startTick),
                endTick: Number(endTick)
            };
        },
        clearPlaybackRange() {
            pointerSelection.cancel();
            cancelRangeTransition();
            pendingRangeHighlight = null;
            committedRange = null;
            rangeLoopingEnabled = false;
            rangeCompletionAwaitingReset = false;
            window.riffloopCommittedBars = null;
            applyLoopMode();
            restoreScoreScrollPolicy();
            api.clearPlaybackRangeHighlight();
        },
        previewRange(firstBar, lastBar, startTick, endTick) {
            pendingRangeHighlight = {
                firstBar: Number(firstBar),
                lastBar: Number(lastBar),
                startTick: Number(startTick),
                endTick: Number(endTick)
            };
            refreshPendingRangeHighlight();
        },
        commitRange(firstBar, lastBar, startTick, endTick) {
            rangeCountInRestarter.cancel();
            const rangeStartTick = Number(startTick);
            rangeCompletionAwaitingReset = false;
            committedRange = {
                startTick: rangeStartTick,
                endTick: Number(endTick),
                firstBar: Number(firstBar),
                lastBar: Number(lastBar)
            };
            rangeLoopingEnabled = true;
            wholeSongLoopingEnabled = false;
            applyLoopMode();
            seekBoth(rangeStartTick, { reveal: false });
            window.riffloop.previewRange(firstBar, lastBar, rangeStartTick, endTick);
            window.riffloopCommittedBars = [
                Number(firstBar),
                Number(lastBar),
                rangeStartTick,
                Number(endTick)
            ];
            window.setTimeout(() => applyRangeScrollPolicy(firstBar, lastBar), 50);
        },
        setRangeLoopingEnabled(enabled) {
            rangeLoopingEnabled = Boolean(enabled) && Boolean(committedRange);
            if (!rangeLoopingEnabled) {
                pointerSelection.cancel();
                rangeCompletionAwaitingReset = false;
                cancelRangeTransition();
            }
            if (rangeLoopingEnabled) wholeSongLoopingEnabled = false;
            applyLoopMode();
            if (rangeLoopingEnabled) {
                applyRangeScrollPolicy(committedRange.firstBar, committedRange.lastBar);
            } else {
                restoreScoreScrollPolicy();
            }
        },
        setWholeSongLoopingEnabled(enabled) {
            wholeSongLoopingEnabled = Boolean(enabled);
            if (wholeSongLoopingEnabled) {
                pointerSelection.cancel();
                rangeLoopingEnabled = false;
                cancelRangeTransition();
            }
            applyLoopMode();
            if (wholeSongLoopingEnabled) restoreScoreScrollPolicy();
        },
        restartRangeWithCountIn() {
            if (!committedRange || !loopCountInEnabled) return;
            rangeCountInRestarter.resume();
        },
        cancelRangePreview() {
            const bars = window.riffloopCommittedBars;
            if (bars) window.riffloop.previewRange(bars[0], bars[1], bars[2], bars[3]);
            else {
                pendingRangeHighlight = null;
                api.clearPlaybackRangeHighlight();
            }
        },
        lifecycle(active) {
            if (!active) {
                playRequestID = null;
                rangeCountInRestarter.cancel();
                transport.pause();
            }
        }
    };

    post("ready");
})();
