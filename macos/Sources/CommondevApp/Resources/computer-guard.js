// This isolated world runs before page scripts. Recheck at event dispatch too:
// the page can move a button between CDP's mouse move, down and up.
(() => {
  let armed, blocked, token;
  globalThis.armInput = (request, id) => {
    armed = request;
    blocked = false;
    token = id;
  };
  function guard(event) {
    if (!event.isTrusted) return;
    const key = event.type === 'keydown' || event.type === 'beforeinput';
    if (!armed || blocked || (key && !armed.focused) ||
        computerDOM(armed, event).error) {
      blocked = true;
      if (token) reportInput(token + ':blocked');
      event.preventDefault();
      event.stopImmediatePropagation();
    } else if (['click', 'contextmenu', 'dblclick', 'drop', 'beforeinput', 'keydown', 'pointerdown', 'mouseup'].includes(event.type)) {
      reportInput(token + ':' + event.type);
    }
  }
  for (const type of ['pointerdown','mousedown','pointerup','mouseup','click','dblclick','contextmenu','keydown','beforeinput','drop'])
    addEventListener(type, guard, {capture: true, passive: false});
})();
