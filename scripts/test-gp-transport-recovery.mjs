import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
const source = readFileSync(new URL('../RiffLoop/Resources/GpWeb/riffloop-gp.js', import.meta.url), 'utf8').replaceAll('\r\n', '\n');
const alphaTab = createRequire(import.meta.url)('../RiffLoop/Resources/GpWeb/alphaTab.min.js');
const implementation = source.slice(source.indexOf('    const createTransportController ='), source.indexOf('    const backingAligner ='));
const createTransport = new Function('alphaTab', `${implementation}; return createTransportController;`)(alphaTab);

// Drive the actual start path, with the same 85 BPM and two-tick bookmark
// that used to skip the first click. Capture only the isolated metronome.
{
    const snap = new Function(source.slice(source.indexOf('    const snappedStartTick ='),
        source.indexOf('    const configureMetronomeEvents')) + ';return snappedStartTick')();
    const bar = { start: 0, end: 3840, masterBar: {timeSignatureDenominator:4},
        tempoChanges:[{tick:0,tempo:85}] };
    const settings = new Function('api','requestedSeek','snappedStartTick','metronomeMasterVolume','committedRange', `
        const rangeLoopingEnabled=!!committedRange, metronomeSubdivisionFactor=1;
        return ({${source.slice(source.indexOf('        alignStart: tick'),source.indexOf('        startCountIn: action'))}}).alignStart;
    `);
    const output = {sampleRate:44100, ready:{on(f){f();}}, sampleRequest:{on(f){this.fire=f;}},
        samplesPlayed:{on(){}}, open(){}, pause(){}, resetSamples(){}, activate(){}, play(){},
        addSamples(samples){this.peak=Math.max(...samples.map(Math.abs));}};
    const player=new alphaTab.synth.AlphaSynth(output,500);
    player.loadSoundFont(new Uint8Array(readFileSync(new URL('../RiffLoop/Resources/GpWeb/soundfont/sonivox.sf3',import.meta.url))),false);
    const midi=new alphaTab.midi.MidiFile();
    midi.addEvent(new alphaTab.midi.TimeSignatureEvent(0,0,4,2,24,8));
    midi.addEvent(new alphaTab.midi.TempoChangeEvent(0,705882));
    midi.addEvent(new alphaTab.midi.EndOfTrackEvent(0,3840));
    player.loadMidiFile(midi);
    player.metronomeVolume=1;
    const api={tickCache:{masterBars:[bar]},playbackSpeed:1,get tickPosition(){return player.tickPosition;},
        set tickPosition(t){player.tickPosition=t;},play:()=>player.play()};
    const align=settings(api,null,snap,1,null);
    for(const corrected of [false,true]){
        player.stop();player.tickPosition=2;output.peak=null;
        const transport=createTransport({api,synthApi:{},canUseBacking:()=>false,alignStart:corrected?align:null});
        transport.play();output.sampleRequest.fire();
        assert.equal(output.peak>0,corrected);
    }
    assert.equal(settings(api,{position:3,user:true},snap,1,null)(4),3);
    assert.equal(settings(api,null,snap,0,null)(3),3);
    assert.equal(settings(api,null,snap,1,{startTick:5,endTick:960})(6),5);
    const bookmark=new Function('requestedSeek',source.slice(source.indexOf('    // AlphaSynth reports'),
        source.indexOf('    let pendingPausedSeek'))+';return bookmarkTick;');
    player.stop();
    for(let i=0,t=0;i<100;i++){
        player.tickPosition=t;
        t=bookmark({position:t})({isSeek:true,currentTick:player.tickPosition});
        assert.equal(t,0);
    }
    for(const bpm of [40,60,85,120,180,240])for(const speed of [0.5,0.75,1,1.5,2])
    for(const denominator of [4,8,16])for(const factor of [1,2,4,8]){
        const step=3840/denominator/factor;
        const b={...bar,start:3840,end:5280,masterBar:{timeSignatureDenominator:denominator},
            tempoChanges:[{tick:3840,tempo:85},{tick:3960,tempo:bpm}]};
        const limit=Math.min(step===30?2:step/20,bpm*speed*0.16);
        for(const sign of [-1,1]){
            const inside=4800+sign*Math.floor(limit),outside=4800+sign*(Math.floor(limit)+1);
            assert.equal(snap(inside,[b],speed,factor),4800);
            assert.equal(snap(outside,[b],speed,factor),outside);
        }
    }
    console.log('GP first click, 100 bookmark restores and 360 tempo/meter/subdivision combinations passed');
}

// The real alphaTab Paused callback snaps back to its last beat. A seek issued
// before this delayed receipt must be restored after that internal callback.
{
    const seeks = [];
    let stateChanged;
    const api = { playerState: 1, playerStateChanged: { on(fn) { stateChanged = fn; } },
        set tickPosition(value) { seeks.push(value); } };
    const seekSource = source.slice(source.indexOf('    let pendingPausedSeek ='), source.indexOf('    const stopTick ='));
    const receiptSource = source.slice(source.indexOf('    api.playerStateChanged.on(state =>'), source.indexOf('    window.setInterval(() =>', source.indexOf('    api.playerStateChanged.on(state =>')));
    const seek = new Function('api', 'alphaTab', `
        const synthApi = {}, transport = { isPlayingIntent: () => false };
        const boundsForTick = () => null, refreshPendingRangeHighlight = () => {};
        let playbackProgressAt = 0;
        ${seekSource}
        ${receiptSource}
        return seekBoth;
    `)(api, alphaTab);
    seek(3840);
    seek(7680); // The newest user target wins.
    api.playerState = 0;
    let prototype = alphaTab.AlphaTabApi.prototype;
    while (!Object.prototype.hasOwnProperty.call(prototype, 'zw')) prototype = Object.getPrototypeOf(prototype);
    prototype.zw.call({ _w: false, Fw: { beat: {} }, Qw: { getBeatStart: () => 0 },
        Mw: api, scrollToCursor() {}, uiFacade: { triggerEvent: (_, __, state) => stateChanged(state) }
    }, { state: 0, stopped: false });
    assert.deepEqual(seeks, [3840, 7680, 0, 7680]);
    stateChanged({ state: 0, stopped: false });
    assert.equal(seeks.length, 4, 'A duplicate receipt cannot replay an old seek');
    console.log('GP explicit seek survives the actual alphaTab pause-to-beat snap callback');
}

// Real worker API, with its asynchronous receipts deliberately held back. The
// transport must stop local output before the worker acknowledges the command.
{
    const scope = {};
    new Function('window', readFileSync(new URL('../RiffLoop/Resources/GpWeb/riffloop-audio.js', import.meta.url), 'utf8'))(scope);
    for (const action of ['pause', 'stop']) {
        const event = () => ({ on() {} });
        const node = () => ({ gain: {}, connect() {}, disconnect() {} });
        const commands = [], callbacks = [], receipts = [];
        const output = {
            context: { createGain: node, createWaveShaper: node, destination: {} },
            ready: event(), sampleRequest: event(), samplesPlayed: event(), sampleRate: 44100,
            open() {}, activate() {}, resetSamples() {}, destroy() {},
            play() { this.running = true; }, pause() { this.running = false; },
            onSamplesPlayed(value) { receipts.push(value); }, running: false
        };
        scope.RiffLoopAudio.install(output, { schedule: callback => callbacks.push(callback), unschedule() {} });
        const worker = { addEventListener() {}, postMessage: message => commands.push(message) };
        const player = new alphaTab.synth.AlphaSynthWebWorkerApi(output, new alphaTab.Settings(), worker);
        const receive = data => player.handleWorkerMessage({ data });
        const api = {
            player, timePosition: 0, tickPosition: 0,
            get playerState() { return player.state; },
            play: () => player.play(), pause: () => player.pause(), stop: () => player.stop()
        };
        const controller = createTransport({ api, synthApi: { pause() {}, stop() {} },
            canUseBacking: () => false, schedule: callback => callbacks.push(callback) });
        for (let cycle = 0; cycle < 20; cycle++) {
            controller.play();
            receive({ cmd: 'alphaSynth.playerStateChanged', state: 1, stopped: false });
            receive({ cmd: 'alphaSynth.output.play' });
            assert.equal(output.running, true);
            controller[action](true);
            assert.equal(output.running, false, `${action}: local output must stop before a worker receipt`);
            assert.equal(output.riffloopDestination.gain.value, 0, 'The shared synth/count-in output must be muted immediately');
            receive({ cmd: 'alphaSynth.output.play' });
            assert.equal(output.running, false, `${action}: a late worker play cannot undo a user stop`);
            output.onSamplesPlayed(128);
            for (const callback of callbacks.splice(0)) callback();
            assert.deepEqual(receipts, [], 'Stopped output cannot advance the cursor');
            controller.toggle();
            assert.equal(controller.isPlayingIntent(), true, 'Replay must not be mistaken for pause while cached worker state is Playing');
            assert.equal(output.riffloopDestination.gain.value, 1 / 32, 'Replay must restore normal output gain');
            assert.equal(commands.at(-1).cmd, 'alphaSynth.play');
            receive({ cmd: 'alphaSynth.output.pause' });
            receive({ cmd: 'alphaSynth.playerStateChanged', state: 0, stopped: true });
            receive({ cmd: 'alphaSynth.output.play' });
            assert.equal(output.running, true, 'A fresh play must reopen output');
        }
    }
    console.log('GP real-worker delayed pause/stop receipts and immediate replay passed (40 cycles)');
}

// Use the shipped synthesizer's actual rejection branch while a replacement MIDI
// is not ready. Rejected play must not leave the next tap acting as a pause.
const synth = { state: alphaTab.synth.PlayerState.Paused, qp: false };
const states = [];
let acceptedStarts = 0;
const api = {
    timePosition: 0, playerState: 0,
    play() {
        if (!synth.qp) return alphaTab.synth.AlphaSynth.prototype.play.call(synth);
        acceptedStarts++; return true;
    },
    pause() {}, stop() {}
};
const transport = createTransport({
    api, synthApi: { pause() {}, stop() {} }, canUseBacking: () => false,
    schedule: () => {}, reportState: (playing) => states.push(playing)
});
transport.toggle();
assert.equal(transport.isPlayingIntent(), false, 'Rejected play must leave the control retryable');
assert.equal(states.at(-1), false, 'Rejected play must not display Playing');
synth.qp = true;
transport.toggle();
assert.equal(acceptedStarts, 1, 'The first tap after replacement player readiness must play');
console.log('GP replacement-player rejection and retry passed');

// Device trace: pause, seek, four-second count-in, then the watchdog runs 7 ms
// after play was requested, before the worker delivers its Playing receipt.
{
    let time = 1000, check, completeCountIn, playingReceipt;
    const reports = [];
    const countIn = { active: false, cancel() { this.active = false; } };
    const api = {
        timePosition: 212000, tickPosition: 203520, playerState: 0,
        playerStateChanged: { on(fn) { playingReceipt = fn; } },
        play() { return true; }, pause() {}, stop() {}
    };
    const reportStart = source.indexOf('        reportState:', source.indexOf('    const transport ='));
    const reportEnd = source.indexOf('\n    });\n    const isPlaybackReady', reportStart);
    const report = source.slice(reportStart + '        reportState:'.length, reportEnd);
    const watchStart = source.indexOf('    api.playerStateChanged.on(state =>');
    const watchEnd = source.indexOf('    document.addEventListener("playing"', watchStart);
    assert.ok(reportStart > 0 && reportEnd > reportStart && watchEnd > watchStart);
    const controller = new Function('createTransport', 'api', 'countIn', 'performance', 'window', 'post', 'alphaTab', `
        let playbackProgressAt = 0;
        const pendingPausedSeek = null;
        const loopTransitioning = false;
        const rangeCountInRestarter = { cancel() {} };
        const transport = createTransport({ api, synthApi: { pause() {}, stop() {} },
            canUseBacking: () => false, schedule: () => {},
            startCountIn: action => { countIn.active = true; window.complete = action; return true; },
            cancelCountIn: () => countIn.cancel(), reportState: ${report} });
        ${source.slice(watchStart, watchEnd)}
        return transport;
    `)(createTransport, api, countIn, { now: () => time }, {
        setInterval(fn) { check = fn; }, set complete(fn) { completeCountIn = fn; }
    }, (name, details) => reports.push({ name, details }), alphaTab);
    controller.pause(true);
    controller.play();
    assert.equal(reports.at(-1).details.scorePlaying, false, 'Count-in must not run the GP stage clock');
    time += 4025;
    check();
    assert.equal(reports.some(e => e.name === 'error'), false, 'Count-in is not a stall');
    countIn.active = false;
    completeCountIn();
    assert.equal(reports.at(-1).details.scorePlaying, false, 'The play request can precede the worker Playing receipt');
    time += 7;
    check();
    assert.equal(reports.some(e => e.name === 'error'), false,
        'A fresh start must get its own grace period before the worker Playing receipt');
    time += 13;
    playingReceipt({ state: 1 });
    time += 3499;
    check();
    assert.equal(reports.some(e => e.name === 'error'), false);
    time += 1;
    check();
    assert.equal(reports.filter(e => e.name === 'error').length, 1,
        'A real lack of playback progress must still pause and report after 3.5 seconds');
    assert.equal(controller.isPlayingIntent(), false);
    console.log('GP four-second count-in/worker receipt race and real stall detection passed');
}

const readyEvents = [];
const readiness = source.slice(source.indexOf('    const isPlaybackReady ='), source.indexOf('    const applyLoopMode ='));
const readyHarness = new Function('post', `
    let scoreHasLoaded = false, didNotifyPlayerReady = false;
    let mainPlayerReadyForScore = false, backingPlayerReadyForScore = false;
    const usesNativeBacking = true, canUseBacking = () => true;
    const api = { isReadyForPlayback: true }, synthApi = { isReadyForPlayback: false };
    ${readiness}
    return {
        load() { resetPlaybackReadiness(); scoreHasLoaded = true; notifyPlayerReady(); },
        ready() { mainPlayerReadyForScore = true; notifyPlayerReady(); }
    };
`)(event => readyEvents.push(event));
readyHarness.load();
assert.equal(readyEvents.length, 0, 'A previous score\'s cached readiness must not enable the new file');
readyHarness.ready();
assert.deepEqual(readyEvents, ['playerReady'], 'Native backing must not wait for the unused WebKit backing player');
readyHarness.load();
assert.equal(readyEvents.length, 1, 'Changing files must invalidate the fresh-ready receipt');
console.log('GP per-score readiness and native-backing independence passed');

// Real AlphaSynth prebuffers count-in samples. WebAudio discards that queue on
// pause, so a manual resume must discard the synth's outstanding sample count.
{
    const score = alphaTab.importer.ScoreLoader.loadScoreFromBytes(readFileSync(new URL('../RiffLoopTests/Fixtures/transport.gp', import.meta.url)));
    const midi = new alphaTab.midi.MidiFile();
    new alphaTab.midi.MidiFileGenerator(score, new alphaTab.Settings(), new alphaTab.midi.AlphaSynthMidiFileHandler(midi)).generate();
    const event = () => ({ on(fn) { this.fn = fn; }, fire(value) { this.fn?.(value); } });
    const output = {
        sampleRate: 44100, ready: event(), sampleRequest: event(), samplesPlayed: event(),
        open() { this.ready.fire(); }, activate() {}, play() {},
        pause() { this.buffer = null; }, resetSamples() { this.buffer = null; },
        addSamples(samples) { this.buffer = samples; }
    };
    const player = new alphaTab.synth.AlphaSynth(output, 0);
    player.loadMidiFile(midi);
    player.playbackSpeed = 0.9;
    player.countInVolume = 1;
    player.playbackRange = { startTick: 7680, endTick: 11520 };
    // AlphaTabApi exposes main-score positions, not the count-in's local tick.
    let lastPosition = 7680, furthestPosition = 7680;
    player.positionChanged.on(position => {
        lastPosition = position.currentTick;
        furthestPosition = Math.max(furthestPosition, lastPosition);
    });
    const api = {
        get playerState() { return player.state; },
        get timePosition() { return player.timePosition; },
        get tickPosition() { return lastPosition; },
        set tickPosition(tick) { player.tickPosition = tick; },
        play: () => player.play(), pause: () => player.pause(), stop: () => player.stop()
    };
    const transport = createTransport({ api, synthApi: { pause() {}, stop() {} },
        canUseBacking: () => false, schedule: () => {} });
    for (let cycle = 0; cycle < 20; cycle++) {
        player.tickPosition = 7680;
        furthestPosition = 7680;
        transport.toggle();
        for (let index = 0; index < 4; index++) output.sampleRequest.fire();
        transport.toggle(); // Pause while count-in audio is buffered.
        transport.toggle();
        for (let index = 0; index < 400 && furthestPosition < 8100; index++) {
            output.sampleRequest.fire();
            if (output.buffer?.length) output.samplesPlayed.fire(output.buffer.length / 2);
        }
        assert.ok(furthestPosition >= 8100, `Count-in pause/resume cycle ${cycle} must reach the score`);
        transport.stop();
    }
    console.log('GP real-synth interrupted count-in recovery passed for 20 cycles');
}
