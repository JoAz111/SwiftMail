// SPDX-License-Identifier: MIT
//
// This file contains executable tests for Mail Rendering Java Script Tests. The tests keep the user-visible contract explicit and use fakes, fixtures, or source inspection where the native app would otherwise require Gmail, Keychain, WebKit, or a packaged app.

import Foundation
import JavaScriptCore
import Testing
@testable import ZenMailNative

@Test func appearanceControllerRestoresNestedClipboardTransactionsExactly() throws {
    let context = try renderingJSContext(
        scriptName: "MailDarkAppearancePolicy.js",
        beforeScript: """
        var performance = { now: function () { return 1; } };
        var target = makeElement('div', 'color:#f0f0f2', {
          'data-zenmail-light-style': 'color:#111111'
        });
        document = makeDocument([target]);
        document.documentElement.classList.add('zen-mail-forced-light');
        var darkSheet = makeElement('style', '', { media: 'not all' });
        var lightSheet = makeElement('style', '', { media: 'all' });
        document.head.appendChild(darkSheet);
        document.head.appendChild(lightSheet);
        globalThis.ZenMailPreparedMailAppearance = {
          startedAt: 0,
          requestedDarkMode: true,
          needsDarkCorrection: false,
          darkRoot: document.body,
          activeAuthorStyle: darkSheet,
          lightAuthorStyle: lightSheet
        };
        """
    )

    let result = context.evaluateScript("""
    var controller = globalThis.ZenMailAppearanceController;
    var first = controller.beginLightSerialization();
    var second = controller.beginLightSerialization();
    var during = [
      document.documentElement.hasAttribute('data-zenmail-dark-mode'),
      document.documentElement.classList.contains('zen-mail-forced-light'),
      darkSheet.getAttribute('media'),
      lightSheet.getAttribute('media'),
      target.getAttribute('style')
    ];
    controller.endLightSerialization(first);
    var afterFirstEnd = target.getAttribute('style');
    controller.endLightSerialization(second);
    during.concat([
      afterFirstEnd,
      document.documentElement.getAttribute('data-zenmail-dark-mode'),
      document.documentElement.classList.contains('zen-mail-forced-light'),
      darkSheet.getAttribute('media'),
      lightSheet.getAttribute('media'),
      target.getAttribute('style')
    ]);
    """)

    let values = try #require(result?.toArray())
    #expect(values[0] as? Bool == false)
    #expect(values[1] as? Bool == true)
    #expect(values[2] as? String == "not all")
    #expect(values[3] as? String == "all")
    #expect(values[4] as? String == "color:#111111")
    #expect(values[5] as? String == "color:#111111")
    #expect(values[6] as? String == "true")
    #expect(values[7] as? Bool == false)
    #expect(values[8] is NSNull)
    #expect(values[9] as? String == "not all")
    #expect(values[10] as? String == "color:#f0f0f2")
}

@Test func appearanceControllerCommitsCompleteLightFallback() throws {
    let context = try renderingJSContext(
        scriptName: "MailDarkAppearancePolicy.js",
        beforeScript: """
        var performance = { now: function () { return 1; } };
        var target = makeElement('div', 'color:#f0f0f2', {
          'data-zenmail-light-style': 'color:#111111'
        });
        document = makeDocument([target]);
        document.documentElement.classList.add('zen-mail-forced-light');
        var darkSheet = makeElement('style', '', { media: 'not all' });
        var lightSheet = makeElement('style', '', { media: 'all' });
        document.head.appendChild(darkSheet);
        document.head.appendChild(lightSheet);
        globalThis.ZenMailPreparedMailAppearance = {
          startedAt: 0,
          requestedDarkMode: true,
          needsDarkCorrection: true,
          darkRoot: null,
          activeAuthorStyle: darkSheet,
          lightAuthorStyle: lightSheet
        };
        """
    )

    let result = context.evaluateScript("""
    [
      document.documentElement.hasAttribute('data-zenmail-dark-mode'),
      document.documentElement.classList.contains('zen-mail-forced-light'),
      document.documentElement.dataset.zenmailAppearance,
      darkSheet.getAttribute('media'),
      lightSheet.getAttribute('media'),
      target.getAttribute('style'),
      target.hasAttribute('data-zenmail-light-style'),
      globalThis.ZenMailAppearanceController.beginLightSerialization()
    ];
    """)

    let values = try #require(result?.toArray())
    #expect(values[0] as? Bool == false)
    #expect(values[1] as? Bool == true)
    #expect(values[2] as? String == "light:missing-canvas")
    #expect(values[3] as? String == "not all")
    #expect(values[4] as? String == "all")
    #expect(values[5] as? String == "color:#111111")
    #expect(values[6] as? Bool == false)
    #expect(values[7] is NSNull)
}

@Test func clipboardRevertDelegatesSerializationToAppearanceController() throws {
    let context = try renderingJSContext(
        scriptName: "MailClipboardRevert.js",
        beforeScript: """
        document = makeDocument([]);
        var began = [];
        var ended = [];
        globalThis.ZenMailAppearanceController = {
          beginLightSerialization: function () {
            var token = began.length + 1;
            began.push(token);
            return token;
          },
          endLightSerialization: function (token) { ended.push(token); }
        };
        """
    )

    let result = context.evaluateScript("""
    document.dispatchEvent({ type: 'copy' });
    document.dispatchEvent({ type: 'cut' });
    document.dispatchEvent({ type: 'dragstart' });
    var pending = __timers.length;
    runTimers();
    [began.join(','), ended.join(','), pending];
    """)

    let values = result?.toArray()
    #expect(values?[0] as? String == "1,2,3")
    #expect(values?[1] as? String == "1,2,3")
    #expect(values?[2] as? Int == 3)
}

@Test func clipboardRevertIsInertWithoutAnActiveDarkTransaction() throws {
    let context = try renderingJSContext(
        scriptName: "MailClipboardRevert.js",
        beforeScript: """
        document = makeDocument([]);
        globalThis.ZenMailAppearanceController = {
          beginLightSerialization: function () { return null; },
          endLightSerialization: function () { throw new Error('unexpected restore'); }
        };
        """
    )

    let result = context.evaluateScript("""
    document.dispatchEvent({ type: 'copy' });
    __timers.length;
    """)

    #expect(result?.toInt32() == 0)
}

@Test func clipboardRevertListensForAllClipboardEventKinds() throws {
    let context = try renderingJSContext(
        scriptName: "MailClipboardRevert.js",
        beforeScript: "document = makeDocument([]);"
    )

    let result = context.evaluateScript("""
    [
      document.listenerCount('copy'),
      document.listenerCount('cut'),
      document.listenerCount('dragstart')
    ];
    """)

    let values = result?.toArray()
    #expect(values?[0] as? Int == 1)
    #expect(values?[1] as? Int == 1)
    #expect(values?[2] as? Int == 1)
}

private func renderingJSContext(scriptName: String, beforeScript: String? = nil) throws -> JSContext {
    let context = JSContext()!
    context.exceptionHandler = { _, value in
        if let value {
            print("JS exception: \(value)")
        }
    }
    context.evaluateScript("""
    var __timers = [];

    function normalizeStyleValue(value) {
      return value == null ? '' : String(value).trim();
    }

    function parseStyleMap(text) {
      var map = {};
      normalizeStyleValue(text).split(';').forEach(function (part) {
        if (!part) return;
        var pieces = part.split(':');
        if (pieces.length < 2) return;
        var prop = pieces.shift().trim().toLowerCase();
        var value = pieces.join(':').trim();
        map[prop] = value;
      });
      return map;
    }

    function serializeStyleMap(map) {
      return Object.keys(map).map(function (prop) { return prop + ':' + map[prop]; }).join(';');
    }

    function matchesSelector(el, selector) {
      selector = selector.trim();
      if (!selector) return false;
      if (selector === 'style') return el.localName === 'style';
      if (selector === 'svg') return el.localName === 'svg';
      if (selector === 'img') return el.localName === 'img';
      if (selector === 'video') return el.localName === 'video';
      if (selector === 'audio') return el.localName === 'audio';
      if (selector === 'canvas') return el.localName === 'canvas';
      if (selector === 'picture') return el.localName === 'picture';
      if (selector === 'source') return el.localName === 'source';
      if (selector === 'iframe') return el.localName === 'iframe';
      if (selector === '[style]') return el.hasAttribute('style');
      if (selector === '[bgcolor]') return el.hasAttribute('bgcolor');
      if (selector === '[color]') return el.hasAttribute('color');
      if (selector === '[text]') return el.hasAttribute('text');
      if (selector === '[link]') return el.hasAttribute('link');
      if (selector === '[vlink]') return el.hasAttribute('vlink');
      if (selector === '[alink]') return el.hasAttribute('alink');
      var attrPresence = selector.match(/^\\[([-a-zA-Z]+)\\]$/);
      if (attrPresence) return el.hasAttribute(attrPresence[1]);
      return false;
    }

    function makeClassList(el) {
      return {
        add: function (name) {
          var parts = el.className ? el.className.split(/\\s+/).filter(Boolean) : [];
          if (parts.indexOf(name) === -1) parts.push(name);
          el.className = parts.join(' ');
          el.attributes.class = el.className;
        },
        remove: function (name) {
          var parts = el.className ? el.className.split(/\\s+/).filter(Boolean) : [];
          el.className = parts.filter(function (part) { return part !== name; }).join(' ');
          if (el.className) el.attributes.class = el.className;
          else delete el.attributes.class;
        },
        contains: function (name) {
          return (el.className ? el.className.split(/\\s+/).filter(Boolean) : []).indexOf(name) !== -1;
        }
      };
    }

    function makeElement(tagName, styleText, attrs, children) {
      var listeners = {};
      var el = {
        tagName: String(tagName || 'div').toUpperCase(),
        localName: String(tagName || 'div').toLowerCase(),
        nodeType: 1,
        attributes: {},
        dataset: {},
        className: '',
        children: [],
        parentElement: null,
        ownerDocument: null,
        textContent: '',
        style: {
          cssText: normalizeStyleValue(styleText),
          getPropertyValue: function (prop) {
            return parseStyleMap(this.cssText)[String(prop).toLowerCase()] || '';
          },
          getPropertyPriority: function (prop) {
            var value = parseStyleMap(this.cssText)[String(prop).toLowerCase()] || '';
            return / !important$/.test(value) ? 'important' : '';
          },
          setProperty: function (prop, value, priority) {
            var map = parseStyleMap(this.cssText);
            map[String(prop).toLowerCase()] = String(value) + (priority ? ' !' + priority : '');
            this.cssText = serializeStyleMap(map);
            el.attributes.style = this.cssText;
          },
          removeProperty: function (prop) {
            var map = parseStyleMap(this.cssText);
            delete map[String(prop).toLowerCase()];
            this.cssText = serializeStyleMap(map);
            if (this.cssText) el.attributes.style = this.cssText;
            else delete el.attributes.style;
          }
        },
        appendChild: function (child) {
          child.parentElement = this;
          child.ownerDocument = this.ownerDocument;
          this.children.push(child);
          return child;
        },
        setAttribute: function (name, value) {
          var key = String(name);
          var stringValue = String(value);
          this.attributes[key] = stringValue;
          if (key === 'style') this.style.cssText = stringValue;
          if (key === 'class') this.className = stringValue;
        },
        getAttribute: function (name) {
          var key = String(name);
          return Object.prototype.hasOwnProperty.call(this.attributes, key) ? this.attributes[key] : null;
        },
        hasAttribute: function (name) {
          return Object.prototype.hasOwnProperty.call(this.attributes, String(name));
        },
        removeAttribute: function (name) {
          var key = String(name);
          delete this.attributes[key];
          if (key === 'style') this.style.cssText = '';
          if (key === 'class') this.className = '';
        },
        addEventListener: function (name, listener) {
          var key = String(name);
          if (!listeners[key]) listeners[key] = [];
          listeners[key].push(listener);
        },
        removeEventListener: function (name, listener) {
          var key = String(name);
          if (!listeners[key]) return;
          listeners[key] = listeners[key].filter(function (entry) { return entry !== listener; });
        },
        dispatchEvent: function (event) {
          var key = event && event.type ? String(event.type) : '';
          (listeners[key] || []).slice().forEach(function (listener) {
            listener.call(this, event);
          }, this);
        },
        listenerCount: function (name) {
          var key = String(name);
          return (listeners[key] || []).length;
        },
        querySelectorAll: function (selector) {
          var selectors = String(selector).split(',').map(function (part) { return part.trim(); }).filter(Boolean);
          var results = [];
          function walk(node) {
            node.children.forEach(function (child) {
              if (selectors.some(function (item) { return matchesSelector(child, item); })) results.push(child);
              walk(child);
            });
          }
          walk(this);
          return results;
        }
      };
      el.classList = makeClassList(el);
      if (styleText) {
        el.attributes.style = normalizeStyleValue(styleText);
      }
      Object.keys(attrs || {}).forEach(function (key) {
        el.setAttribute(key, attrs[key]);
      });
      (children || []).forEach(function (child) { el.appendChild(child); });
      return el;
    }

    function makeDocument(bodyChildren, options) {
      options = options || {};
      var listeners = {};
      var doc = {
        readyState: 'complete',
        __styleTexts: options.styleTexts || [],
        defaultView: null,
        body: makeElement('body', '', {}),
        head: makeElement('head', '', {}),
        documentElement: makeElement('html', '', {}),
        createElement: function (tagName) {
          var el = makeElement(tagName, '', {});
          el.ownerDocument = doc;
          return el;
        },
        querySelectorAll: function (selector) {
          if (selector === 'meta[name=\"color-scheme\"]' && options.metaColorScheme) {
            return [{
              getAttribute: function (name) {
                return name === 'content' ? options.metaColorScheme : null;
              }
            }];
          }
          if (selector === 'style') {
            return this.__styleTexts.map(function (text) { return { textContent: text }; }).concat(this.head.querySelectorAll('style'));
          }
          return this.documentElement.querySelectorAll(selector);
        },
        addEventListener: function (name, listener) {
          var key = String(name);
          if (!listeners[key]) listeners[key] = [];
          listeners[key].push(listener);
        },
        removeEventListener: function (name, listener) {
          var key = String(name);
          if (!listeners[key]) return;
          listeners[key] = listeners[key].filter(function (entry) { return entry !== listener; });
        },
        dispatchEvent: function (event) {
          var key = event && event.type ? String(event.type) : '';
          (listeners[key] || []).slice().forEach(function (listener) {
            listener.call(this, event);
          }, this);
        },
        listenerCount: function (name) {
          var key = String(name);
          return (listeners[key] || []).length;
        },
        getComputedStyle: function (el) {
          return {
            getPropertyValue: function (prop) {
              var lower = String(prop).toLowerCase();
              if (el.__computed && Object.prototype.hasOwnProperty.call(el.__computed, lower)) return el.__computed[lower];
              return el.style.getPropertyValue(lower);
            }
          };
        }
      };
      doc.defaultView = doc;
      doc.documentElement.ownerDocument = doc;
      doc.head.ownerDocument = doc;
      doc.body.ownerDocument = doc;
      doc.documentElement.appendChild(doc.head);
      doc.documentElement.appendChild(doc.body);
      (bodyChildren || []).forEach(function (child) {
        child.ownerDocument = doc;
        doc.body.appendChild(child);
      });
      return doc;
    }

    function setTimeout(callback) {
      __timers.push(callback);
      return __timers.length;
    }

    function clearTimeout(id) {
      __timers[id - 1] = null;
    }

    function runTimers() {
      var timers = __timers.slice();
      __timers = [];
      timers.forEach(function (callback) {
        if (callback) callback();
      });
    }
    """)

    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/ZenMailNative/Resources/MailRendering")
        .appendingPathComponent(scriptName)
    if let beforeScript {
        context.evaluateScript(beforeScript)
    }
    context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
    return context
}
