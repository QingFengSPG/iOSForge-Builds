(function () {
  "use strict";

  var WATERMARK_PATTERNS = [
    /记住本站域名[^\n]*/g,
    /天才一秒记住[^\n]*/g,
    /一秒记住[^\n]*/g,
    /手机版阅读网址[^\n]*/g,
    /请收藏本站[^\n]*/g,
    /本章未完[，,]?点击下一页继续阅读[^\n]*/g,
    /最新章节[！!。.\s]*$/gm,
    /www\.[a-zA-Z0-9-]+\.[a-zA-Z]{2,}/gi
  ];

  var CHAPTER_REGEX = /第[零一二三四五六七八九十百千万0-9]+[章回节卷集话]/;
  var NUMERIC_PREFIX_REGEX = /^\s*\d{1,5}[.、:：\s]+.{1,40}$/;
  var TOC_BACK_KEYWORDS = ["目录", "章节列表", "返回书页", "全部章节", "返回目录", "章节目录"];

  function isHiddenOrNoise(el) {
    if (!el || el.nodeType !== 1) return true;
    var tag = el.tagName ? el.tagName.toLowerCase() : "";
    if (["script", "style", "noscript", "nav", "header", "footer", "aside", "iframe"].indexOf(tag) !== -1) {
      return true;
    }
    var cls = (el.className && typeof el.className === "string" ? el.className : "").toLowerCase();
    var id = (el.id ? el.id : "").toLowerCase();
    var marker = cls + " " + id;
    if (/(comment|sidebar|footer|header|nav|menu|recommend|relat|share|copyright|advert|banner)/.test(marker)) {
      return true;
    }
    return false;
  }

  function countMatches(text, regex) {
    var m = text.match(regex);
    return m ? m.length : 0;
  }

  function computeContentScore(el) {
    var text = (el.innerText || el.textContent || "").trim();
    if (text.length < 40) return -9999;

    var hanziCount = countMatches(text, /[\u4e00-\u9fa5]/g);
    var punctCount = countMatches(text, /[，。！？“”]/g);

    var anchorChars = 0;
    var anchors = el.querySelectorAll("a");
    for (var i = 0; i < anchors.length; i++) {
      anchorChars += (anchors[i].textContent || "").trim().length;
    }

    return hanziCount * 1.0 + punctCount * 3.0 - anchorChars * 5.0;
  }

  function cleanParagraphsFromNode(node) {
    var clone = node.cloneNode(true);
    var removeTags = clone.querySelectorAll("script, style, noscript, iframe, ins, button, form");
    for (var i = 0; i < removeTags.length; i++) {
      if (removeTags[i].parentNode) {
        removeTags[i].parentNode.removeChild(removeTags[i]);
      }
    }

    // 剔除广告或导航跳转链接
    var links = clone.querySelectorAll("a");
    for (var j = 0; j < links.length; j++) {
      var linkText = (links[j].textContent || "").trim();
      if (linkText.length < 30 || /(上一章|下一章|目录|书签|报错|催更|推荐)/.test(linkText)) {
        if (links[j].parentNode) {
          links[j].parentNode.removeChild(links[j]);
        }
      }
    }

    var html = clone.innerHTML || "";
    html = html
      .replace(/<br\s*\/?>/gi, "\n")
      .replace(/<\/(p|div|li|h[1-6])>/gi, "\n");

    var temp = document.createElement("div");
    temp.innerHTML = html;
    var rawText = temp.innerText || temp.textContent || "";

    for (var k = 0; k < WATERMARK_PATTERNS.length; k++) {
      rawText = rawText.replace(WATERMARK_PATTERNS[k], "");
    }

    var lines = rawText.split(/\r?\n/);
    var paragraphs = [];
    for (var m = 0; m < lines.length; m++) {
      var trimmed = lines[m].replace(/\u00a0/g, " ").trim();
      if (trimmed.length > 0) {
        paragraphs.push(trimmed);
      }
    }
    return paragraphs.join("\n\n");
  }

  function extractContent(customContentSelector) {
    if (customContentSelector) {
      var customEl = document.querySelector(customContentSelector);
      if (customEl) {
        var customText = cleanParagraphsFromNode(customEl);
        if (customText.length > 20) {
          return customText;
        }
      }
    }

    var candidates = document.querySelectorAll("div, article, section");
    var bestNode = null;
    var bestScore = 0;

    for (var i = 0; i < candidates.length; i++) {
      var el = candidates[i];
      if (isHiddenOrNoise(el)) continue;
      var score = computeContentScore(el);
      if (score > bestScore) {
        bestScore = score;
        bestNode = el;
      }
    }

    if (!bestNode || bestScore < 60) {
      return "";
    }
    return cleanParagraphsFromNode(bestNode);
  }

  function resolveAbsoluteURL(href) {
    if (!href) return "";
    var trimmed = href.trim();
    if (!trimmed || trimmed.indexOf("javascript:") === 0 || trimmed === "#") {
      return "";
    }
    try {
      return new URL(trimmed, window.location.href).href;
    } catch (e) {
      return "";
    }
  }

  function findTocBackURL() {
    var anchors = document.querySelectorAll("a");
    for (var i = 0; i < anchors.length; i++) {
      var a = anchors[i];
      var text = (a.textContent || "").trim();
      if (!text || text.length > 14) continue;
      for (var k = 0; k < TOC_BACK_KEYWORDS.length; k++) {
        if (text.indexOf(TOC_BACK_KEYWORDS[k]) !== -1) {
          var abs = resolveAbsoluteURL(a.getAttribute("href"));
          if (abs && abs !== window.location.href) {
            return abs;
          }
        }
      }
    }
    return "";
  }

  function extractChapters(customTocSelector) {
    var seen = {};
    var chapters = [];

    function pushAnchor(a) {
      var title = (a.textContent || "").trim();
      var url = resolveAbsoluteURL(a.getAttribute("href"));
      if (!title || !url) return;
      if (seen[url]) return;
      seen[url] = true;
      chapters.push({ title: title, url: url });
    }

    if (customTocSelector) {
      var customLinks = document.querySelectorAll(customTocSelector);
      for (var c = 0; c < customLinks.length; c++) {
        pushAnchor(customLinks[c]);
      }
      if (chapters.length > 0) {
        return chapters;
      }
    }

    var containers = document.querySelectorAll("div, ul, dl, section, tbody");
    var bestLinks = [];
    var bestChapterHits = 0;

    for (var i = 0; i < containers.length; i++) {
      var container = containers[i];
      if (isHiddenOrNoise(container)) continue;

      var links = container.querySelectorAll("a");
      if (links.length < 5) continue;

      var matched = [];
      var chapterHits = 0;
      for (var j = 0; j < links.length; j++) {
        var a = links[j];
        var t = (a.textContent || "").trim();
        var href = resolveAbsoluteURL(a.getAttribute("href"));
        if (!t || !href) continue;

        if (CHAPTER_REGEX.test(t) || NUMERIC_PREFIX_REGEX.test(t)) {
          chapterHits++;
          matched.push(a);
        } else if (t.length >= 2 && t.length <= 45) {
          matched.push(a);
        }
      }

      if (chapterHits > bestChapterHits || (chapterHits === bestChapterHits && matched.length > bestLinks.length)) {
        bestChapterHits = chapterHits;
        bestLinks = matched;
      }
    }

    for (var k = 0; k < bestLinks.length; k++) {
      pushAnchor(bestLinks[k]);
    }
    return chapters;
  }

  function inferBookTitle() {
    var h1 = document.querySelector("h1");
    if (h1 && h1.textContent) {
      var h1Text = h1.textContent.trim();
      if (h1Text.length > 0 && h1Text.length <= 40) {
        return h1Text;
      }
    }
    var rawTitle = (document.title || "未命名书籍").trim();
    var split = rawTitle.split(/[-_|—]/);
    return split[0] ? split[0].trim() : rawTitle;
  }

  function inferAuthor() {
    var metaAuthor = document.querySelector("meta[name='author'], meta[property='og:novel:author']");
    if (metaAuthor) {
      var content = (metaAuthor.getAttribute("content") || "").trim();
      if (content) return content;
    }
    return null;
  }

  window.__mediaHubExtract = function (ruleJSON) {
    var rule = {};
    if (ruleJSON && typeof ruleJSON === "string") {
      try {
        rule = JSON.parse(ruleJSON) || {};
      } catch (e) {
        rule = {};
      }
    }

    var content = extractContent(rule.contentSelector || null);
    var chapters = extractChapters(rule.tocSelector || null);
    var tocBackURL = findTocBackURL();

    // 若当前页既有大量目录链接又几乎无正文，则判定为目录页；反之若有长正文则为正文页
    var isContentPage = content.length >= 160 && chapters.length < 15;

    return JSON.stringify({
      pageURL: window.location.href,
      title: inferBookTitle(),
      author: inferAuthor(),
      isContentPage: isContentPage,
      tocBackURL: tocBackURL,
      content: content,
      chapters: chapters
    });
  };
})();
