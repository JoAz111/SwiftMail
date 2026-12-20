// MailClipboardRevert
//
// Rich-text serialization should carry the sender's light appearance rather
// than ZenMail's runtime dark overrides.
(function () {
  'use strict';

  function temporarilyUseLightAppearance() {
    var controller = globalThis.ZenMailAppearanceController;
    if (!controller) return;
    var token = controller.beginLightSerialization();
    if (token == null) return;
    setTimeout(function () {
      controller.endLightSerialization(token);
    }, 0);
  }

  document.addEventListener('copy', temporarilyUseLightAppearance, true);
  document.addEventListener('cut', temporarilyUseLightAppearance, true);
  document.addEventListener('dragstart', temporarilyUseLightAppearance, true);
})();
