/* Neo Launcher · web. No hace falta tocar este archivo: la configuración está en config.js. */
(function () {
  "use strict";

  var cfg = window.NEO_CONFIG || {};
  var don = cfg.donaciones || {};

  /* ---------- GitHub: se detecta solo si la web está en usuario.github.io/repositorio ---------- */
  var ghUser = (cfg.githubUsuario || "").trim();
  var ghRepo = (cfg.githubRepositorio || "").trim();
  var host = location.hostname;
  if (/\.github\.io$/i.test(host)) {
    if (!ghUser) ghUser = host.split(".")[0];
    var first = location.pathname.split("/").filter(Boolean)[0];
    if (first && !/\.html?$/i.test(first)) ghRepo = first;
  }
  var repoUrl = ghUser && ghRepo ? "https://github.com/" + ghUser + "/" + ghRepo : "";
  var dmgName = cfg.nombreDmg || "NeoLauncher.dmg";

  /* ---------- textos en inglés (el español está en index.html) ---------- */
  var EN = {
    skip: "Skip to content",
    nav_features: "Features", nav_games: "Games", nav_install: "Install", nav_faq: "FAQ", nav_donate: "Donate",
    hero_eyebrow: "Version", hero_free: "free and open source",
    hero_title: "Your Windows games, on your Apple&nbsp;Silicon Mac.",
    hero_lead: "Neo Launcher installs, organizes and launches Steam and Epic games with its own engine, <strong>NeoEngine</strong>. No CrossOver license and no Terminal required.",
    hero_download: "Download for macOS", hero_support: "Support the project",
    hero_req: "macOS 15.4 or later · Apple Silicon", hero_all: "All releases and source code",
    mock_library: "Library", mock_store: "Store", mock_downloads: "Downloads", mock_settings: "Settings",
    mock_downloading: "Downloading… 62%", mock_paused: "Pause", works: "Works",
    strip_wine: "from CrossOver 26.3 source", strip_d3d: "by Apple: DirectX 11 &amp; 12 → Metal",
    strip_msync: "fast synchronization", strip_result: "Neo Launcher’s engine",
    feat_title: "Everything you need to play",
    feat_lead: "A native macOS app, built with SwiftUI, that does the heavy lifting for you.",
    f1_t: "Steam and Epic together", f1_d: "One library with the games on your Mac and the ones in your account you haven’t downloaded yet.",
    f2_t: "Smart downloads", f2_d: "Pause or cancel any time. They keep going even if you close the app.",
    f3_t: "Per-game settings", f3_d: "MetalFX upscaling, FPS HUD, sync mode and launch arguments.",
    f4_t: "Compatibility at a glance", f4_d: "Badges, crash detection and a filter for games whose anti-cheat doesn’t work on Mac.",
    f5_t: "Store with deals", f5_d: "Steam and Epic deals in one place.",
    f6_t: "First-run assistant", f6_d: "Four guided steps: Python, engine, D3DMetal and Steam. No Terminal.",
    f7_t: "Desktop shortcuts", f7_d: "Launch your games from the Desktop, like any other app.",
    f8_t: "Support report", f8_d: "One button builds a .zip with the logs, no passwords, to report bugs.",
    games_title: "Tested games",
    games_lead: "Tested on a MacBook Neo (A18 Pro, 8 GB RAM) running macOS 27. If you try another game, let us know how it went.",
    games_tell: "Tell us how it went →",
    th_game: "Game", th_store: "Store", th_status: "Status",
    ac_note: "Its original menu doesn’t run on Wine, so Neo Launcher starts the race directly.",
    inst_title: "Install it in 4 steps",
    s1_t: "Download the installer", s1_d: "Get <code>NeoLauncher.dmg</code> with the button below.",
    s2_t: "Drag it to Applications", s2_d: "Open the .dmg and drag <strong>Neo Launcher</strong> into the <strong>Applications</strong> folder.",
    s3_t: "Click “Open Anyway”", s3_d: "The first time, macOS blocks it because it isn’t signed. Go to <strong>System Settings › Privacy &amp; Security</strong> and click <strong>Open Anyway</strong>.",
    s4_t: "Follow the assistant", s4_d: "It sets up the engine, takes you to download D3DMetal from Apple with your Apple ID and installs Steam. Sign in and play.",
    req_title: "What you need",
    req_1: "A Mac with <strong>Apple Silicon</strong> (M1 or newer, or MacBook Neo). Intel Macs don’t work.",
    req_2: "<strong>macOS 15.4</strong> (Sequoia) or later.",
    req_3: "A free <strong>Apple ID</strong>, to download Apple’s Game Porting Toolkit.",
    req_4: "About <strong>10 GB free</strong>, plus space for your games.",
    req_5: "An internet connection during setup.",
    req_guide: "Full guide and troubleshooting →",
    don_eyebrow: "Made by the community, for the community",
    don_title: "Support Neo Launcher",
    don_lead: "Neo Launcher is free and open source, and it will stay that way. If it helps you, a donation helps test more games and keep the engine up to date.",
    goal_t: "Next goal: sign the app",
    goal_d: "The Apple Developer Program costs US$99 per year. With it the app can be signed and notarized, and it opens without the “Open Anyway” step.",
    don_fine: "Donating is optional and unlocks nothing: every feature is for everyone.",
    don_alt: "Can’t donate? This helps a lot too:",
    don_star: "Star it on GitHub", don_share: "Share this site",
    faq_title: "Frequently asked questions",
    q1: "Is it really free?", a1: "Yes. Neo Launcher is free and open source (GPL-3.0). Donations are optional.",
    q2: "Do I need to buy CrossOver?", a2: "No. NeoEngine is Wine built from CrossOver’s public source code, which is LGPL. No CrossOver license needed.",
    q3: "Does it work on an Intel Mac?", a3: "No. D3DMetal, the piece that translates DirectX to Metal, requires Apple Silicon.",
    q4: "Why do I have to download D3DMetal separately?", a4: "D3DMetal is part of Apple’s Game Porting Toolkit and its license doesn’t allow redistribution. The assistant takes you to Apple’s page, you download it with your free Apple ID and the app installs it for you.",
    q5: "macOS says the app is damaged or can’t be verified", a5: "That happens with apps not signed by Apple. Go to System Settings › Privacy &amp; Security and click “Open Anyway”. If it says the app is damaged, check the install guide: it has a step-by-step fix.",
    q6: "Do Valorant or Fortnite work?", a6: "No. Games with kernel-level anti-cheat don’t work with any Wine engine. Neo Launcher hides them or offers to play them in the cloud.",
    q7: "I have 8 GB of RAM, is that enough?", a7: "Yes, it was tested on an 8 GB Mac. Close other heavy apps, like browsers or Xcode, while you play.",
    q8: "I found a bug, how do I report it?", a8: "In the app go to Settings › Help › “Create report”. It saves a .zip with the logs, no passwords. Review it and send it by email or open an issue on GitHub.",
    foot_disclaimer: "Independent project. Not affiliated with or endorsed by Apple, Valve, Epic Games or CodeWeavers. Steam, Epic Games and game names are trademarks of their respective owners.",
    foot_project: "Project", foot_code: "Source code", foot_releases: "Releases", foot_issues: "Report a bug",
    foot_licenses: "Licenses",
    foot_lic: "Neo Launcher: GPL-3.0 or later. NeoEngine (Wine): LGPL-2.1 or later. D3DMetal belongs to Apple and is not included."
  };

  var UI = {
    es: {
      title: "Neo Launcher · Juegos de Windows en tu Mac con Apple Silicon",
      toggle: "EN", toggleLabel: "Change language to English",
      copied: "Link copiado. ¡Gracias por compartir!",
      noGithub: "Falta poner githubUsuario en config.js",
      betaPre: "Probá la beta ", betaPost: ": lo más nuevo, todavía en prueba",
      betaTitle: "Versión de prueba: puede tener errores. La estable es la del botón «Descargar».",
      shareText: "Neo Launcher: juegos de Windows de Steam y Epic en tu Mac con Apple Silicon. Gratis.",
      platforms: {
        cafecito: ["Cafecito", "Desde Argentina · en pesos, con Mercado Pago o tarjeta"],
        kofi: ["Ko-fi", "Desde cualquier país · con tarjeta o PayPal"],
        paypal: ["PayPal", "Mandá lo que quieras con PayPal"],
        mercadopago: ["Mercado Pago", "En pesos · transferencia o tarjeta"]
      }
    },
    en: {
      title: "Neo Launcher · Windows games on your Apple Silicon Mac",
      toggle: "ES", toggleLabel: "Cambiar el idioma a español",
      copied: "Link copied. Thanks for sharing!",
      noGithub: "Set githubUsuario in config.js",
      betaPre: "Try beta ", betaPost: ": the newest features, still in testing",
      betaTitle: "Test version: it may have bugs. The stable one is under the Download button.",
      shareText: "Neo Launcher: Steam and Epic Windows games on your Apple Silicon Mac. Free.",
      platforms: {
        cafecito: ["Cafecito", "From Argentina · pesos, Mercado Pago or card"],
        kofi: ["Ko-fi", "From any country · card or PayPal"],
        paypal: ["PayPal", "Send any amount with PayPal"],
        mercadopago: ["Mercado Pago", "Pesos · bank transfer or card"]
      }
    }
  };

  /* ---------- plataformas de donación ---------- */
  var PLATFORMS = [
    { key: "cafecito", color: "#9a6236", icon: "☕", url: function (v) { return "https://cafecito.app/" + v; } },
    { key: "kofi", color: "#13a8e8", icon: "🌎", url: function (v) { return "https://ko-fi.com/" + v; } },
    { key: "paypal", color: "#0070e0", icon: "P", url: function (v) { return "https://paypal.me/" + v; } },
    { key: "mercadopago", color: "#00a6e0", icon: "$", url: null }
  ];

  function cleanUser(v) {
    return String(v || "").trim()
      .replace(/^@/, "")
      .replace(/^(https?:\/\/)?(www\.)?(cafecito\.app|ko-fi\.com|paypal\.me)\//i, "")
      .replace(/\/+$/, "");
  }

  function linkFor(p) {
    var raw = String(don[p.key] || "").trim();
    if (!raw) return "";
    if (/^https:\/\//i.test(raw)) return raw;     // pegaste el link completo: se usa tal cual
    if (!p.url) return "";                        // Mercado Pago necesita el link completo
    var u = cleanUser(raw);
    return u ? p.url(encodeURIComponent(u)) : "";
  }

  var lang = "es";

  function renderDonations() {
    var box = document.getElementById("donate-buttons");
    var warn = document.getElementById("config-warning");
    var t = UI[lang].platforms;
    var live = PLATFORMS.map(function (p) { return { p: p, href: linkFor(p) }; }).filter(function (x) { return x.href; });
    var demo = live.length === 0;
    var list = demo ? PLATFORMS.slice(0, 3).map(function (p) { return { p: p, href: "" }; }) : live;

    warn.hidden = !demo;
    box.innerHTML = "";
    list.forEach(function (x, i) {
      var a = document.createElement("a");
      a.className = "don" + (i === 0 ? " don--featured" : "") + (demo ? " is-demo" : "");
      a.style.setProperty("--c", x.p.color);
      if (demo) {
        a.href = "#donar";
        a.setAttribute("aria-disabled", "true");
        a.addEventListener("click", function (e) { e.preventDefault(); });
      } else {
        a.href = x.href;
        a.target = "_blank";
        a.rel = "noopener";
      }
      a.innerHTML =
        '<span class="don__logo" aria-hidden="true">' + x.p.icon + "</span>" +
        '<span class="don__text"><strong></strong><span></span></span>' +
        '<span class="don__go" aria-hidden="true">→</span>';
      a.querySelector("strong").textContent = t[x.p.key][0];
      a.querySelector(".don__text span").textContent = t[x.p.key][1];
      box.appendChild(a);
    });
    if (demo && window.console) console.info("[Neo Launcher] Completá tus usuarios de donación en config.js");
  }

  /* ---------- links de GitHub, mail, versión ---------- */
  function setLinks() {
    var guide = lang === "es" ? "INSTALACION.md" : "INSTALL.md";
    var map = {
      "data-download": repoUrl ? repoUrl + "/releases/latest/download/" + encodeURIComponent(dmgName) : "",
      "data-releases": repoUrl ? repoUrl + "/releases" : "",
      "data-repo": repoUrl,
      "data-issues": repoUrl ? repoUrl + "/issues/new" : "",
      "data-guide": repoUrl ? repoUrl + "/blob/main/" + guide : ""
    };
    Object.keys(map).forEach(function (attr) {
      document.querySelectorAll("[" + attr + "]").forEach(function (el) {
        if (map[attr]) {
          el.href = map[attr];
          if (attr !== "data-download") { el.target = "_blank"; el.rel = "noopener"; }
          el.onclick = null;
        } else {
          el.href = "#";
          el.onclick = function (e) { e.preventDefault(); toast(UI[lang].noGithub); };
        }
      });
    });
    if (cfg.email) {
      document.querySelectorAll("[data-email]").forEach(function (el) {
        el.href = "mailto:" + cfg.email;
        if (el.classList.contains("mail")) el.textContent = cfg.email;
      });
    }
    showRelease();
  }

  /* ---------- versión y tamaño: se leen del último Release estable de GitHub ----------
     En la misma consulta se busca una beta (Release marcado como «pre-release») más nueva
     que la estable: si hay, aparece el link «Probá la beta». */
  var release = { version: cfg.version, size: cfg.tamanoDmg };
  var beta = null;   // { version, url, note }
  function showRelease() {
    document.querySelectorAll("[data-version]").forEach(function (el) { el.textContent = release.version || el.textContent; });
    document.querySelectorAll("[data-size]").forEach(function (el) { el.textContent = release.size || el.textContent; });
    renderBeta();
  }
  function renderBeta() {
    var a = document.getElementById("beta-link");
    if (!a) return;
    if (!beta) { a.hidden = true; return; }
    var t = a.querySelector(".beta__text");
    t.textContent = UI[lang].betaPre;
    var b = document.createElement("strong");
    b.textContent = beta.version;
    t.appendChild(b);
    // La descripción entre paréntesis del nombre del Release está en español: solo se muestra en español.
    t.appendChild(document.createTextNode(lang === "es" && beta.note ? " · " + beta.note : UI[lang].betaPost));
    a.href = beta.url;
    a.title = UI[lang].betaTitle;
    a.hidden = false;
  }
  function loadRelease() {
    if (!repoUrl || !window.fetch) return;
    fetch("https://api.github.com/repos/" + ghUser + "/" + ghRepo + "/releases?per_page=15", { headers: { Accept: "application/vnd.github+json" } })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (list) {
        if (!Array.isArray(list)) return;
        var published = list.filter(function (r) { return r && !r.draft && r.tag_name; });
        var stable = published.filter(function (r) { return !r.prerelease; })[0];
        var pre = published.filter(function (r) { return r.prerelease; })[0];
        if (stable) {
          release.version = String(stable.tag_name).replace(/^v/i, "");
          (stable.assets || []).forEach(function (a) {
            if (a.name === dmgName && a.size) release.size = Math.round(a.size / 1e6) + " MB";
          });
        }
        if (pre && (!stable || new Date(pre.published_at) > new Date(stable.published_at))) {
          var m = /\(([^)]+)\)\s*$/.exec(pre.name || "");
          beta = {
            version: String(pre.tag_name).replace(/^v/i, ""),
            url: pre.html_url || repoUrl + "/releases/tag/" + encodeURIComponent(pre.tag_name),
            note: m ? m[1] : ""
          };
        }
        showRelease();
      })
      .catch(function () {});
  }

  /* ---------- idioma ---------- */
  var nodes = Array.prototype.slice.call(document.querySelectorAll("[data-i18n]"));
  var ES = {};
  nodes.forEach(function (el) { ES[el.getAttribute("data-i18n") + "|" + nodes.indexOf(el)] = el.innerHTML; });

  function setLang(next) {
    lang = next === "en" ? "en" : "es";
    nodes.forEach(function (el, i) {
      var key = el.getAttribute("data-i18n");
      el.innerHTML = lang === "en" && EN[key] != null ? EN[key] : ES[key + "|" + i];
    });
    document.documentElement.lang = lang;
    document.title = UI[lang].title;
    var btn = document.getElementById("lang-toggle");
    btn.textContent = UI[lang].toggle;
    btn.setAttribute("aria-label", UI[lang].toggleLabel);
    try { localStorage.setItem("neo-lang", lang); } catch (e) {}
    renderDonations();
    setLinks();
  }

  /* ---------- aviso flotante y compartir ---------- */
  var toastTimer;
  function toast(msg) {
    var el = document.getElementById("toast");
    el.textContent = msg;
    el.classList.add("is-on");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { el.classList.remove("is-on"); }, 2600);
  }

  document.getElementById("share-btn").addEventListener("click", function () {
    var url = location.href.split("#")[0];
    if (navigator.share) {
      navigator.share({ title: "Neo Launcher", text: UI[lang].shareText, url: url }).catch(function () {});
    } else if (navigator.clipboard) {
      navigator.clipboard.writeText(url).then(function () { toast(UI[lang].copied); });
    } else {
      prompt("", url);
    }
  });

  document.getElementById("lang-toggle").addEventListener("click", function () {
    setLang(lang === "es" ? "en" : "es");
  });

  var saved = null;
  try { saved = localStorage.getItem("neo-lang"); } catch (e) {}
  var browser = (navigator.language || "es").toLowerCase();
  setLang(saved || (browser.indexOf("es") === 0 ? "es" : "en"));
  loadRelease();
})();
