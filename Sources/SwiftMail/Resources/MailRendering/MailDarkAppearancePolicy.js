// SwiftMailDarkAppearancePolicy
//
// Plans the final appearance from browser-computed author styles, then commits
// either one dark override batch or one complete light fallback.
(() => {
  "use strict";

  const prepared = globalThis.SwiftMailPreparedMailAppearance;
  if (!prepared || !prepared.requestedDarkMode) return;

  const stashedAttributes = ["style"];
  const stashedSelector = stashedAttributes
    .map(attribute => `[data-swiftmail-light-${attribute}]`)
    .join(", ");
  const darkElementLimit = 2000;
  const appearanceBudgetMilliseconds = 24;
  const preservedTags = new Set(["img", "picture", "video", "audio", "canvas", "svg"]);

  function setAttributeValue(element, attribute, value) {
    if (value) element.setAttribute(attribute, value);
    else element.removeAttribute(attribute);
  }

  function applyStashedAttributes(consume) {
    const undo = [];
    for (const element of document.querySelectorAll(stashedSelector)) {
      for (const attribute of stashedAttributes) {
        const stash = `data-swiftmail-light-${attribute}`;
        if (!element.hasAttribute(stash)) continue;
        if (!consume) {
          undo.push({
            element,
            attribute,
            hadAttribute: element.hasAttribute(attribute),
            value: element.getAttribute(attribute)
          });
        }
        setAttributeValue(element, attribute, element.getAttribute(stash) || "");
        if (consume) element.removeAttribute(stash);
      }
    }
    return undo;
  }

  function restoreAttributes(undo) {
    for (const entry of undo) {
      if (entry.hadAttribute) entry.element.setAttribute(entry.attribute, entry.value || "");
      else entry.element.removeAttribute(entry.attribute);
    }
  }

  function mediaState(style) {
    return style
      ? { style, hadMedia: style.hasAttribute("media"), media: style.getAttribute("media") }
      : null;
  }

  function restoreMedia(state) {
    if (!state) return;
    if (state.hadMedia) state.style.setAttribute("media", state.media || "");
    else state.style.removeAttribute("media");
  }

  function activateLightSheets() {
    if (prepared.activeAuthorStyle) prepared.activeAuthorStyle.setAttribute("media", "not all");
    if (prepared.lightAuthorStyle) prepared.lightAuthorStyle.setAttribute("media", "all");
  }

  function activateDarkCandidate() {
    if (prepared.activeAuthorStyle) prepared.activeAuthorStyle.removeAttribute("media");
    if (prepared.lightAuthorStyle) prepared.lightAuthorStyle.setAttribute("media", "not all");
    const html = document.documentElement;
    html.setAttribute("data-swiftmail-dark-mode", "true");
    html.classList.remove("swiftmail-forced-light");
  }

  function forceLightPresentation() {
    const html = document.documentElement;
    html.removeAttribute("data-swiftmail-dark-mode");
    html.classList.add("swiftmail-forced-light");
    const surfaces = [html, document.body].concat(
      Array.from(document.querySelectorAll(".sm-email-canvas, .sm-email-author-styled"))
    ).filter(Boolean);
    for (const surface of surfaces) {
      surface.style.setProperty("color-scheme", "light", "important");
      surface.style.setProperty("background-color", "#ffffff", "important");
      surface.style.setProperty("color", "var(--sm-email-force-light-fg)", "important");
    }
  }

  function stashLightInlineStyle(element) {
    if (!element.hasAttribute("data-swiftmail-light-style")) {
      element.setAttribute("data-swiftmail-light-style", element.getAttribute("style") || "");
    }
  }

  function applyDarkOverrides(overrides) {
    for (const [element, property, value] of overrides) {
      stashLightInlineStyle(element);
      element.style.setProperty(property, value, "important");
    }
  }

  function appearanceController() {
    let mode = "candidate";
    let nextSerializationToken = 0;
    const serializationTokens = new Set();
    let serializationUndo = null;

    function commit(plan) {
      if (mode !== "candidate") return;
      if (plan.kind === "dark") {
        applyDarkOverrides(plan.overrides);
        document.documentElement.dataset.swiftmailAppearance = "dark";
        mode = "dark";
        return;
      }

      applyStashedAttributes(true);
      forceLightPresentation();
      activateLightSheets();
      document.documentElement.dataset.swiftmailAppearance = `light:${plan.reason}`;
      mode = "light";
    }

    function beginLightSerialization() {
      if (mode !== "dark") return null;
      const token = ++nextSerializationToken;
      serializationTokens.add(token);
      if (serializationTokens.size > 1) return token;

      const html = document.documentElement;
      serializationUndo = {
        attributes: applyStashedAttributes(false),
        darkMode: html.getAttribute("data-swiftmail-dark-mode"),
        hadForcedLight: html.classList.contains("swiftmail-forced-light"),
        activeMedia: mediaState(prepared.activeAuthorStyle),
        lightMedia: mediaState(prepared.lightAuthorStyle)
      };
      html.removeAttribute("data-swiftmail-dark-mode");
      html.classList.add("swiftmail-forced-light");
      activateLightSheets();
      return token;
    }

    function endLightSerialization(token) {
      if (!serializationTokens.delete(token) || serializationTokens.size) return;
      const undo = serializationUndo;
      serializationUndo = null;
      if (!undo) return;

      restoreAttributes(undo.attributes);
      const html = document.documentElement;
      if (undo.darkMode == null) html.removeAttribute("data-swiftmail-dark-mode");
      else html.setAttribute("data-swiftmail-dark-mode", undo.darkMode);
      if (!undo.hadForcedLight) html.classList.remove("swiftmail-forced-light");
      restoreMedia(undo.activeMedia);
      restoreMedia(undo.lightMedia);
    }

    return Object.freeze({
      commit,
      beginLightSerialization,
      endLightSerialization
    });
  }

  function clamp(value, minimum, maximum) {
    return Math.max(minimum, Math.min(maximum, value));
  }

  function parsedColor(value) {
    const text = String(value || "").trim().toLowerCase();
    const hex = text.match(/^#([0-9a-f]{6})([0-9a-f]{2})?$/);
    if (hex) {
      return {
        r: parseInt(hex[1].slice(0, 2), 16),
        g: parseInt(hex[1].slice(2, 4), 16),
        b: parseInt(hex[1].slice(4, 6), 16),
        a: hex[2] ? parseInt(hex[2], 16) / 255 : 1
      };
    }
    if ((!text.startsWith("rgb(") && !text.startsWith("rgba(")) || !text.endsWith(")")) {
      return null;
    }
    const parts = text.slice(text.indexOf("(") + 1, -1)
      .replace(/[,/]/g, " ")
      .trim()
      .split(/\s+/);
    if (parts.length !== 3 && parts.length !== 4) return null;
    const component = (part, maximum) => {
      const percentage = part.endsWith("%");
      const number = Number(percentage ? part.slice(0, -1) : part);
      if (!Number.isFinite(number)) return null;
      return clamp(percentage ? number * maximum / 100 : number, 0, maximum);
    };
    const r = component(parts[0], 255);
    const g = component(parts[1], 255);
    const b = component(parts[2], 255);
    const a = parts.length === 4 ? component(parts[3], 1) : 1;
    return r == null || g == null || b == null || a == null ? null : { r, g, b, a };
  }

  function paletteToken(style, property) {
    const css = style.getPropertyValue(property).trim();
    const color = parsedColor(css);
    return color ? { ...color, css } : null;
  }

  function palette() {
    const style = getComputedStyle(document.documentElement);
    const darkCanvas = paletteToken(style, "--sm-email-bg");
    const lightText = paletteToken(style, "--sm-email-fg");
    const darkText = paletteToken(style, "--sm-email-force-light-fg");
    const darkBorder = paletteToken(style, "--sm-email-dark-border");
    return darkCanvas && lightText && darkText && darkBorder
      ? { darkCanvas, lightText, darkText, darkBorder }
      : null;
  }

  function serializedColor(color, opaqueValue) {
    if (color.a >= 0.999 && (opaqueValue || color.css)) return opaqueValue || color.css;
    const r = Math.round(color.r);
    const g = Math.round(color.g);
    const b = Math.round(color.b);
    if (color.a >= 0.999) return `rgb(${r},${g},${b})`;
    return `rgba(${r},${g},${b},${Math.round(color.a * 1000) / 1000})`;
  }

  function luminance(color) {
    const channel = value => {
      const normalized = clamp(value / 255, 0, 1);
      return normalized <= 0.03928
        ? normalized / 12.92
        : Math.pow((normalized + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * channel(color.r) + 0.7152 * channel(color.g) + 0.0722 * channel(color.b);
  }

  function contrast(first, second) {
    const light = Math.max(luminance(first), luminance(second));
    const dark = Math.min(luminance(first), luminance(second));
    return (light + 0.05) / (dark + 0.05);
  }

  function composited(foreground, background) {
    const alpha = foreground.a + background.a * (1 - foreground.a);
    if (alpha <= 0) return { r: 0, g: 0, b: 0, a: 0 };
    return {
      r: (foreground.r * foreground.a + background.r * background.a * (1 - foreground.a)) / alpha,
      g: (foreground.g * foreground.a + background.g * background.a * (1 - foreground.a)) / alpha,
      b: (foreground.b * foreground.a + background.b * background.a * (1 - foreground.a)) / alpha,
      a: alpha
    };
  }

  function neutral(color) {
    return Math.max(color.r, color.g, color.b) - Math.min(color.r, color.g, color.b) <= 35;
  }

  function mixed(first, second, amount) {
    return {
      r: first.r + (second.r - first.r) * amount,
      g: first.g + (second.g - first.g) * amount,
      b: first.b + (second.b - first.b) * amount,
      a: first.a + (second.a - first.a) * amount
    };
  }

  function blendedToContrast(color, target, background) {
    let lower = 0;
    let upper = 1;
    for (let attempt = 0; attempt < 12; attempt += 1) {
      const midpoint = (lower + upper) / 2;
      const candidate = mixed(color, target, midpoint);
      if (contrast(composited(candidate, background), background) >= 4.55) upper = midpoint;
      else lower = midpoint;
    }
    return mixed(color, target, upper);
  }

  function semanticText(color, token, endpoint, background) {
    const preservedAlpha = { ...token, a: color.a };
    if (contrast(composited(preservedAlpha, background), background) >= 4.5) {
      return preservedAlpha;
    }
    if (contrast(token, background) >= 4.55) {
      return blendedToContrast(preservedAlpha, token, background);
    }
    if (contrast(token, background) >= 4.5) return token;
    return blendedToContrast(token, endpoint, background);
  }

  function readableText(color, background, colors) {
    if (contrast(composited(color, background), background) >= 4.5) return null;
    const black = { r: 0, g: 0, b: 0, a: 1 };
    const white = { r: 255, g: 255, b: 255, a: 1 };
    const prefersDarkText = contrast(black, background) >= contrast(white, background);
    if (neutral(color)) {
      return prefersDarkText
        ? semanticText(color, colors.darkText, black, background)
        : semanticText(color, colors.lightText, white, background);
    }
    return blendedToContrast(color, prefersDarkText ? black : white, background);
  }

  function hasDirectText(element) {
    for (let node = element.firstChild; node; node = node.nextSibling) {
      if (node.nodeType === 3 && node.nodeValue.trim()) return true;
    }
    return false;
  }

  function boundedElements(root, deadline) {
    const stack = [root];
    const elements = [];
    while (stack.length) {
      const element = stack.pop();
      elements.push(element);
      if (elements.length > darkElementLimit) return { reason: "element-limit" };
      if (elements.length % 32 === 0 && performance.now() >= deadline) {
        return { reason: "time-budget" };
      }
      for (let index = element.children.length - 1; index >= 0; index -= 1) {
        if (elements.length + stack.length >= darkElementLimit) {
          return { reason: "element-limit" };
        }
        if (index % 32 === 0 && performance.now() >= deadline) {
          return { reason: "time-budget" };
        }
        stack.push(element.children[index]);
      }
    }
    return { elements };
  }

  function textBearingElements(elements, deadline) {
    const containsText = new WeakSet();
    for (let index = elements.length - 1; index >= 0; index -= 1) {
      if (index % 32 === 0 && performance.now() >= deadline) return null;
      const element = elements[index];
      if (hasDirectText(element)
          || Array.from(element.children).some(child => containsText.has(child))) {
        containsText.add(element);
      }
    }
    return containsText;
  }

  function lightPlan(reason) {
    return { kind: "light", reason };
  }

  function plannedDarkAppearance(root, elements, colors, deadline) {
    const containsText = textBearingElements(elements, deadline);
    if (!containsText) return lightPlan("time-budget");
    const stack = [{ element: root, background: colors.darkCanvas }];
    const overrides = [];
    let processed = 0;

    while (stack.length) {
      if (processed % 16 === 0 && performance.now() >= deadline) {
        return lightPlan("time-budget");
      }
      processed += 1;
      const entry = stack.pop();
      const element = entry.element;
      const computed = getComputedStyle(element);
      const bearsText = containsText.has(element);

      if (preservedTags.has(element.localName.toLowerCase())) {
        if (bearsText) return lightPlan("text-bearing-media");
        continue;
      }
      if (bearsText) {
        if (computed.display === "contents") return lightPlan("boxless-text");
        if (computed.backgroundImage && computed.backgroundImage !== "none") {
          return lightPlan("complex-background");
        }
        if (Number(computed.opacity) < 0.999) return lightPlan("partial-opacity");
        if (computed.mixBlendMode && computed.mixBlendMode !== "normal") {
          return lightPlan("mix-blend-mode");
        }
        if (computed.backgroundBlendMode && computed.backgroundBlendMode !== "normal") {
          return lightPlan("background-blend-mode");
        }
      }

      let localBackground = parsedColor(computed.backgroundColor);
      if (!localBackground) {
        if (bearsText) return lightPlan("unsupported-background-color");
        continue;
      }
      if (localBackground.a > 0 && neutral(localBackground) && luminance(localBackground) > 0.32) {
        localBackground = { ...colors.darkCanvas, a: localBackground.a };
        overrides.push([
          element,
          "background-color",
          serializedColor(localBackground, colors.darkCanvas.css)
        ]);
      }
      const effectiveBackground = composited(localBackground, entry.background);

      if (hasDirectText(element)) {
        const text = parsedColor(computed.color);
        if (!text) return lightPlan("unsupported-text-color");
        const corrected = readableText(text, effectiveBackground, colors);
        if (corrected) overrides.push([element, "color", serializedColor(corrected)]);
      }

      if (luminance(effectiveBackground) < 0.25) {
        for (const side of ["Top", "Right", "Bottom", "Left"]) {
          if (computed[`border${side}Style`] === "none"
              || parseFloat(computed[`border${side}Width`]) <= 0) continue;
          const border = parsedColor(computed[`border${side}Color`]);
          if (!border || border.a <= 0 || !neutral(border) || luminance(border) <= 0.24) continue;
          overrides.push([
            element,
            `border-${side.toLowerCase()}-color`,
            serializedColor({ ...colors.darkBorder, a: border.a }, colors.darkBorder.css)
          ]);
        }
      }

      for (let index = element.children.length - 1; index >= 0; index -= 1) {
        stack.push({ element: element.children[index], background: effectiveBackground });
      }
    }
    return { kind: "dark", overrides };
  }

  function darkAppearancePlan() {
    const deadline = prepared.startedAt + appearanceBudgetMilliseconds;
    if (performance.now() >= deadline) return lightPlan("time-budget");
    if (!prepared.needsDarkCorrection) return { kind: "dark", overrides: [] };
    if (!prepared.darkRoot) return lightPlan("missing-canvas");
    const bounded = boundedElements(prepared.darkRoot, deadline);
    if (!bounded.elements) return lightPlan(bounded.reason);
    const colors = palette();
    if (!colors) return lightPlan("missing-palette");
    return plannedDarkAppearance(prepared.darkRoot, bounded.elements, colors, deadline);
  }

  const controller = appearanceController();
  globalThis.SwiftMailAppearanceController = controller;
  const started = Number.isFinite(prepared.startedAt) ? prepared.startedAt : performance.now();
  let plan;
  try {
    activateDarkCandidate();
    plan = darkAppearancePlan();
    controller.commit(plan);
  } catch (_) {
    controller.commit(lightPlan("policy-error"));
  }
  if (prepared.darkRoot) {
    prepared.darkRoot.setAttribute(
      "data-swiftmail-appearance-duration-ms",
      (performance.now() - started).toFixed(3)
    );
  }
})();
