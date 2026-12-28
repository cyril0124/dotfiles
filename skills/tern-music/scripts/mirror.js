function publishPlayer(ctrl, channel) {
  const spectrum = new Uint8Array(211);
  const sendStatus = () => channel.postMessage({ status: ctrl.status() });
  ctrl.onChange(sendStatus);
  sendStatus();
  channel.onmessage = async ({ data }) => {
    switch (data.action) {
      case 'status': sendStatus(); break;
      case 'frame': {
        const { playing, elapsedSec } = ctrl.status();
        if (!playing) return sendStatus();
        ctrl.analyser.getByteFrequencyData(spectrum);
        channel.postMessage({ elapsedSec, spectrum });
        break;
      }
      case 'togglePause': await ctrl.togglePause(); break;
      case 'setVolume': ctrl.setVolume(data.value); break;
      case 'seek': await ctrl.seek(data.value); break;
      case 'replay': await ctrl.replay(); break;
      case 'fadeOut': await ctrl.fadeOut(data.value); break;
    }
  };
}

function mountMirror(channel) {
  let status, sync, restart, timer;
  let spectrum = new Uint8Array(211);
  const send = (action, value) => channel.postMessage({ action, value });
  const ctrl = {
    frameDriven: true,
    status: () => status,
    analyser: {
      get frequencyBinCount() { return spectrum.length; },
      getByteFrequencyData(buffer) { buffer.set(spectrum); },
    },
    onChange(fn) { sync = fn; },
    onReplay(fn) { restart = fn; },
    togglePause: () => send('togglePause'),
    setVolume: value => send('setVolume', value),
    seek: value => send('seek', value),
    replay: () => send('replay'),
    fadeOut: value => send('fadeOut', value),
  };

  function requestUpdate(refreshStatus = false) {
    clearTimeout(timer);
    if (document.hidden) return;
    send(refreshStatus || !status ? 'status' : 'frame');
    // A mirror can open before the audio page has installed its channel handler.
    timer = setTimeout(requestUpdate, 1000);
  }

  channel.onmessage = ({ data }) => {
    if (document.hidden) return;
    const previous = status;
    if (data.status) {
      status = data.status;
    } else if (data.spectrum && status?.playing) {
      spectrum = data.spectrum;
      status.elapsedSec = data.elapsedSec;
    } else {
      return;
    }
    clearTimeout(timer);
    if (!previous) mountPlayerUI(ctrl);
    else if (previous.stopped && !status.stopped) restart();
    else sync();
    if (status.playing) timer = setTimeout(requestUpdate, 50);
  };
  document.addEventListener('visibilitychange', () => requestUpdate(true));
  requestUpdate();
}
