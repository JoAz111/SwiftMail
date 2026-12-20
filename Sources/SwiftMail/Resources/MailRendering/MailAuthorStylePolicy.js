// SwiftMailAuthorStylePolicy
//
// Author CSS is stored inertly by MailHTMLSanitizer. WebKit parses it here,
// inside an app-owned content world, before accepted declarations are applied.
(() => {
  "use strict";

  const appearanceStartedAt = performance.now();
  const inlineAttribute = "data-swiftmail-author-style";
  const sheetsAttribute = "data-swiftmail-author-stylesheets";
  const allowedProperties = new Set([
    "background", "background-blend-mode", "background-clip", "background-color",
    "background-image", "background-origin", "background-position", "background-repeat",
    "background-size", "border", "border-bottom", "border-bottom-color",
    "border-bottom-left-radius", "border-bottom-right-radius", "border-bottom-style",
    "border-bottom-width", "border-collapse", "border-color", "border-left",
    "border-left-color", "border-left-style", "border-left-width", "border-radius",
    "border-right", "border-right-color", "border-right-style", "border-right-width",
    "border-spacing", "border-style", "border-top", "border-top-color",
    "border-top-left-radius", "border-top-right-radius", "border-top-style",
    "border-top-width", "border-width", "box-sizing", "break-after", "break-before",
    "break-inside", "caption-side", "clear", "color", "column-count", "column-fill",
    "column-gap", "column-rule", "column-rule-color", "column-rule-style",
    "column-rule-width", "column-span", "column-width", "columns", "direction",
    "display", "empty-cells", "float", "font", "font-family", "font-feature-settings",
    "align-items", "justify-content", "flex-basis", "flex-grow", "flex-shrink",
    "flex-direction", "flex-wrap", "row-gap", "grid-template-columns",
    "grid-column-start", "grid-column-end",
    "font-kerning", "font-size", "font-size-adjust", "font-stretch", "font-style",
    "font-synthesis", "font-variant", "font-variant-caps", "font-variant-east-asian",
    "font-variant-ligatures", "font-variant-numeric", "font-weight", "height",
    "image-orientation", "image-resolution", "isolation", "letter-spacing",
    "line-break", "line-height", "list-style", "list-style-position",
    "list-style-type", "margin", "margin-bottom", "margin-left", "margin-right",
    "margin-top", "max-height", "max-width", "min-height", "min-width",
    "mix-blend-mode", "object-fit", "object-position", "opacity", "outline",
    "outline-color", "outline-style", "outline-width", "overflow", "overflow-x",
    "overflow-y", "padding", "padding-bottom", "padding-left", "padding-right",
    "padding-top", "page-break-after", "page-break-before", "page-break-inside",
    "quotes", "table-layout", "text-align", "text-align-last", "text-combine-upright",
    "text-decoration", "text-decoration-color", "text-decoration-line",
    "text-decoration-style", "text-emphasis", "text-emphasis-color",
    "text-emphasis-style", "text-indent", "text-justify", "text-orientation",
    "text-overflow", "text-transform", "text-underline-position", "unicode-bidi",
    "vertical-align", "white-space", "width", "word-break", "word-spacing",
    "word-wrap", "writing-mode", "zoom"
  ]);
  const mediaFeatures = new Set([
    "min-width", "max-width", "min-device-width", "max-device-width",
    "orientation", "min-resolution", "max-resolution"
  ]);
  const unstablePseudos = new Set([
    "active", "after", "any-link", "autofill", "before", "checked",
    "disabled", "enabled", "first-letter", "first-line", "focus",
    "focus-visible", "focus-within", "fullscreen", "hover", "indeterminate",
    "link", "modal", "open", "placeholder-shown", "read-only", "read-write",
    "required", "target", "user-invalid", "valid", "visited"
  ]);
  const remoteImages = document.documentElement.dataset.swiftmailRemoteImages === "true";
  const requestedDarkMode =
    document.documentElement.dataset.swiftmailRequestedDarkMode === "true";

  function safeValue(value) {
    const lower = value.toLowerCase();
    if (lower.includes("expression(") || lower.includes("javascript:") ||
        lower.includes("@import") || lower.includes("behavior:") ||
        lower.includes("-moz-binding")) return false;

    const occurrences = lower.match(/url\s*\(/g) || [];
    if (!occurrences.length) return true;
    const matches = Array.from(value.matchAll(/url\(\s*(?:"([^"]*)"|'([^']*)'|([^)]*))\s*\)/gi));
    if (matches.length !== occurrences.length) return false;
    return matches.every(match => {
      const url = (match[1] || match[2] || match[3] || "").trim();
      if (!url || url.includes("\\")) return false;
      const scheme = url.split(":", 1)[0].toLowerCase();
      if (scheme === "data") return /^data:image\/(?:png|jpeg|jpg|gif|webp|bmp|avif)[;,]/i.test(url);
      if (scheme === "cid" || scheme === "swiftmail-render") return true;
      if (scheme === "http" || scheme === "https") return remoteImages;
      return false;
    });
  }

  function affectsContrast(property) {
    return property === "color"
      || property === "opacity"
      || property === "mix-blend-mode"
      || property === "background-blend-mode"
      || property.startsWith("background")
      || property.startsWith("border")
      || property === "outline"
      || property === "outline-color"
      || property === "column-rule"
      || property === "column-rule-color"
      || property === "text-decoration"
      || property === "text-decoration-color"
      || property === "text-emphasis"
      || property === "text-emphasis-color";
  }

  function unsafeInUnstableContext(property, value) {
    return affectsContrast(property)
      || (property === "display" && value.trim().toLowerCase() === "contents");
  }

  function unstableSelector(selector) {
    if (selector.includes("::")) return true;
    const names = Array.from(selector.matchAll(/:([a-z-]+)/gi), match => match[1].toLowerCase());
    return selector.includes("[") || names.some(name => unstablePseudos.has(name));
  }

  function declarations(style, omitContrastProperties = false) {
    const accepted = [];
    for (let index = 0; index < style.length; index += 1) {
      const property = style[index].toLowerCase();
      const value = style.getPropertyValue(property).trim();
      if (!allowedProperties.has(property) || !value || !safeValue(value)
          || (omitContrastProperties && unsafeInUnstableContext(property, value))) continue;
      // Permit short column grids without unbounded repetition or implicit tracks.
      if (property === "grid-template-columns" && !boundedColumns(value)) continue;
      if (property.startsWith("grid-column-") &&
          !/^(?:auto|(?:span\s+|-)?(?:[1-9]|1\d|2[0-4]))$/.test(value)) continue;
      const priority = style.getPropertyPriority(property);
      accepted.push(`${property}:${value}${priority ? " !important" : ""}`);
    }
    return accepted.join(";");
  }

  function boundedColumns(value) {
    if (value.length > 256) return false;
    const repeat = value.match(/^repeat\((\d{1,2}),\s*(.+)\)$/);
    const tracks = repeat ? repeat[2] : value;
    const count = repeat ? Number(repeat[1]) : 1;
    if (!count || /(?:repeat|var|attr|env|calc)\(/i.test(tracks)) return false;
    return count * tracks.replace(/minmax\([^()]+\)/g, "minmax").split(/\s+/).length <= 24;
  }

  function mediaAllowed(text) {
    const lower = text.toLowerCase();
    if (!/^[a-z0-9\s():.\-\/,]+$/.test(lower)) return false;
    // A feature-only condition has an implicit "all" media type. Check every
    // branch, including lists that combine that syntax with explicit "screen".
    return lower.split(",").every(query => {
      const parts = query.trim().split(/\s+and\s+/);
      if (/^(?:only\s+)?(?:all|screen)$/.test(parts[0])) parts.shift();
      return parts.every(part => {
        const feature = part.match(/^\(\s*([a-z-]+)\s*:\s*[^()]+\)$/);
        return feature && mediaFeatures.has(feature[1]);
      });
    });
  }

  function appearanceMedia(text) {
    const lower = text.trim().toLowerCase();
    if (lower.includes(",")) return null;
    const parts = lower.split(/\s+and\s+/);
    const appearanceParts = parts.filter(part =>
      /^\(\s*prefers-color-scheme\s*:\s*(?:dark|light)\s*\)$/.test(part)
    );
    if (appearanceParts.length !== 1) return null;
    const match = appearanceParts[0].match(/:\s*(dark|light)\s*\)$/);
    if (!match) return null;

    const remaining = parts.filter(part => part !== appearanceParts[0]);
    if (!remaining.length) return { mode: match[1], condition: null };
    let condition = remaining.join(" and ");
    if (condition.startsWith("(")) condition = `all and ${condition}`;
    return mediaAllowed(condition) ? { mode: match[1], condition } : null;
  }

  function wrappedMedia(condition, css) {
    return condition ? `@media ${condition}{${css}}` : css;
  }

  function consumeRule(budget, mode) {
    if (budget[mode] <= 0) return false;
    budget[mode] -= 1;
    return true;
  }

  function filteredRulePair(
    rules,
    budget,
    modes = { dark: true, light: true },
    unstableContext = false
  ) {
    const dark = [];
    const light = [];
    for (const rule of rules) {
      const includeDark = modes.dark && consumeRule(budget, "dark");
      const includeLight = modes.light && consumeRule(budget, "light");
      if (!includeDark && !includeLight) break;

      if (rule.type === CSSRule.STYLE_RULE) {
        if (rule.selectorText.includes(":has(")) continue;
        const darkBody = includeDark
          ? declarations(rule.style, unstableContext || unstableSelector(rule.selectorText))
          : "";
        const lightBody = includeLight ? declarations(rule.style) : "";
        if (darkBody) dark.push(`${rule.selectorText}{${darkBody}}`);
        if (lightBody) light.push(`${rule.selectorText}{${lightBody}}`);
        continue;
      }
      if (rule.type !== CSSRule.MEDIA_RULE) continue;

      const appearance = appearanceMedia(rule.conditionText);
      if (appearance) {
        const mode = appearance.mode;
        const childModes = {
          dark: includeDark && mode === "dark",
          light: includeLight && mode === "light"
        };
        if (!childModes.dark && !childModes.light) continue;
        const pair = filteredRulePair(
          rule.cssRules,
          budget,
          childModes,
          unstableContext || appearance.condition !== null
        );
        if (appearance.mode === "dark" && pair.dark) {
          dark.push(wrappedMedia(appearance.condition, pair.dark));
        } else if (appearance.mode === "light" && pair.light) {
          light.push(wrappedMedia(appearance.condition, pair.light));
        }
      } else if (mediaAllowed(rule.conditionText)) {
        const childModes = {
          dark: includeDark,
          light: includeLight
        };
        const pair = filteredRulePair(
          rule.cssRules,
          budget,
          childModes,
          unstableContext || rule.conditionText.includes("(")
        );
        if (pair.dark) dark.push(wrappedMedia(rule.conditionText, pair.dark));
        if (pair.light) light.push(wrappedMedia(rule.conditionText, pair.light));
      }
    }
    return { dark: dark.join("\n"), light: light.join("\n") };
  }

  function filteredSheetPair(sheets, includeDark) {
    const budget = { dark: 2000, light: 2000 };
    const dark = [];
    const light = [];
    for (const sheet of sheets) {
      const pair = filteredRulePair(
        sheet.cssRules,
        budget,
        { dark: includeDark, light: true }
      );
      if (pair.dark) dark.push(pair.dark);
      if (pair.light) light.push(pair.light);
    }
    return { dark: dark.join("\n"), light: light.join("\n") };
  }

  function makeStyle(attribute, css, media) {
    if (!css) return null;
    const style = document.createElement("style");
    style.setAttribute(attribute, "true");
    if (media) style.setAttribute("media", media);
    style.textContent = css;
    document.head.appendChild(style);
    return style;
  }

  let hasAcceptedInlineStyles = false;
  for (const element of document.querySelectorAll(`[${inlineAttribute}]`)) {
    const source = element.getAttribute(inlineAttribute) || "";
    element.removeAttribute(inlineAttribute);
    if (source.length > 65536) continue;
    const scratch = document.createElement("div").style;
    scratch.cssText = source;
    const accepted = declarations(scratch);
    if (accepted) {
      hasAcceptedInlineStyles = true;
      if (requestedDarkMode) element.setAttribute("data-swiftmail-light-style", accepted);
      element.style.cssText = accepted;
    } else {
      element.removeAttribute("style");
    }
  }

  let activeAuthorStyle = null;
  let lightAuthorStyle = null;
  const template = document.querySelector(`template[${sheetsAttribute}]`);
  if (template) {
    try {
      const encoded = template.getAttribute(sheetsAttribute) || "";
      if (encoded.length <= 524288 && typeof CSSStyleSheet === "function") {
        const sources = JSON.parse(atob(encoded));
        const sheets = [];
        for (const source of sources) {
          if (typeof source !== "string" || source.length > 262144) continue;
          const sheet = new CSSStyleSheet();
          sheet.replaceSync(source);
          sheets.push(sheet);
        }
        const pair = filteredSheetPair(sheets, requestedDarkMode);
        activeAuthorStyle = makeStyle(
          "data-swiftmail-filtered-author-style",
          requestedDarkMode ? pair.dark : pair.light,
          requestedDarkMode ? "not all" : null
        );
        if (requestedDarkMode) {
          lightAuthorStyle = makeStyle(
            "data-swiftmail-filtered-light-author-style",
            pair.light,
            "all"
          );
        }
      }
    } catch (_) {
      // The safe inline fallback remains visible if a malformed sheet fails.
    }
    template.remove();
  }

  const darkRoot = document.querySelector(".sm-email-canvas");
  globalThis.SwiftMailPreparedMailAppearance = Object.freeze({
    startedAt: appearanceStartedAt,
    requestedDarkMode,
    needsDarkCorrection: requestedDarkMode && (
      hasAcceptedInlineStyles
      || activeAuthorStyle !== null
      || lightAuthorStyle !== null
      || (darkRoot && darkRoot.querySelector("[style], [bgcolor], [color]") !== null)
    ),
    darkRoot,
    activeAuthorStyle,
    lightAuthorStyle
  });
})();
