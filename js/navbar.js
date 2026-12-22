(() => {
  const nav = document.getElementById('navbar');
  const toggle = nav.querySelector('.nav-toggle');
  const links = nav.querySelector('.nav-links');
  const mobile = window.matchMedia('(max-width: 760px)');
  const hover = window.matchMedia('(hover: hover) and (pointer: fine)');
  const lab = nav.querySelector('.nav-lab');
  const labTrigger = lab.querySelector('summary');
  const labPanel = lab.querySelector('.nav-lab-panel');
  const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  let closeTimer;
  let hoverOpened = false;

  function closeLab() {
    clearTimeout(closeTimer);
    lab.classList.remove('nav-lab-closing');
    labPanel.inert = false;
    lab.open = false;
    hoverOpened = false;
  }

  function animateLabClose() {
    if (reducedMotion.matches) {
      closeLab();
      return;
    }
    clearTimeout(closeTimer);
    labPanel.inert = true;
    lab.classList.add('nav-lab-closing');
    closeTimer = setTimeout(closeLab, 220);
  }

  function setOpen(open, restoreFocus = false) {
    nav.classList.toggle('nav-open', open);
    toggle.setAttribute('aria-expanded', String(open));
    toggle.setAttribute('aria-label', open ? 'Close navigation menu' : 'Open navigation menu');
    if (restoreFocus) toggle.focus();
    links.inert = mobile.matches && !open;
    if (!open) closeLab();
  }

  toggle.hidden = false;
  nav.classList.add('nav-ready');
  setOpen(false);
  toggle.addEventListener('click', () => setOpen(toggle.getAttribute('aria-expanded') !== 'true'));
  labTrigger.addEventListener('click', event => {
    if (!mobile.matches && hoverOpened && event.detail > 0 && lab.open) {
      event.preventDefault();
      hoverOpened = false;
      return;
    }
    if (!mobile.matches) return;
    if (lab.classList.contains('nav-lab-closing')) {
      event.preventDefault();
      clearTimeout(closeTimer);
      lab.classList.remove('nav-lab-closing');
      labPanel.inert = false;
    } else if (lab.open) {
      event.preventDefault();
      animateLabClose();
    }
  });
  lab.addEventListener('pointerenter', event => {
    if (!mobile.matches && hover.matches && event.pointerType === 'mouse') {
      clearTimeout(closeTimer);
      lab.classList.remove('nav-lab-closing');
      labPanel.inert = false;
      if (!lab.open) hoverOpened = true;
      lab.open = true;
    }
  });
  lab.addEventListener('pointerleave', event => {
    if (!mobile.matches && event.pointerType === 'mouse' && lab.open && !labPanel.contains(document.activeElement)) {
      animateLabClose();
    }
  });
  labPanel.addEventListener('animationend', event => {
    if (event.animationName === 'nav-lab-hide' && lab.classList.contains('nav-lab-closing')) closeLab();
  });
  lab.addEventListener('focusout', event => {
    if (!lab.contains(event.relatedTarget)) closeLab();
  });
  links.addEventListener('click', event => {
    if (!event.target.closest('a')) return;
    if (!mobile.matches && labPanel.contains(document.activeElement)) labTrigger.focus();
    setOpen(false, mobile.matches);
  });
  document.addEventListener('keydown', event => {
    if (event.key !== 'Escape') return;
    if (lab.open) {
      if (lab.contains(document.activeElement)) labTrigger.focus();
      closeLab();
    } else if (nav.classList.contains('nav-open')) {
      setOpen(false, true);
    }
  });
  document.addEventListener('click', event => {
    if (!nav.contains(event.target)) setOpen(false);
    else if (!lab.contains(event.target)) closeLab();
  });
  nav.addEventListener('focusout', event => {
    if (!nav.contains(event.relatedTarget)) setOpen(false);
  });
  mobile.addEventListener('change', () => setOpen(false));
})();
