if (location.protocol === "http:" && !["localhost", "127.0.0.1"].includes(location.hostname)) {
  location.replace(location.href.replace("http:", "https:"));
}

const $ = (id) => document.getElementById(id);
const config = window.PORTAL_CONFIG;
const TOKEN = "sommertour-portal-token";
let bearbeiteteFahrt = null;
let meldungTimer;

function el(tag, props = {}, ...kinder) {
  const e = Object.assign(document.createElement(tag), props);
  e.append(...kinder);
  return e;
}

function melde(text, fehler = false) {
  clearTimeout(meldungTimer);
  $("meldung").textContent = text;
  $("meldung").classList.toggle("fehler", fehler);
  $("meldung").hidden = !text;
  if (!text) return;
  $("meldung").scrollIntoView({ block: "nearest" });
  if (!fehler) meldungTimer = setTimeout(() => melde(""), 5000);
}

async function api(name, daten = {}) {
  let antwort;
  try {
    antwort = await fetch(`${config.url.replace(/\/+$/, "")}/rest/v1/rpc/portal_${name}`, {
      method: "POST",
      headers: { "Content-Type": "application/json", apikey: config.key },
      body: JSON.stringify(daten),
    });
  } catch {
    throw new Error("Keine Verbindung. Bitte prüfe dein Internet und versuche es erneut.");
  }
  const inhalt = await antwort.json().catch(() => ({}));
  if (antwort.ok) return inhalt;
  if (antwort.status === 401 && inhalt.code === "PT401") zeigeLogin();
  // Nur eigene Meldungen der Datenbankfunktionen anzeigen, keine technischen Fehler
  const eigene = ["P0001", "PT401", "PT403"].includes(inhalt.code);
  throw new Error(eigene ? inhalt.message : "Das hat nicht geklappt. Bitte versuche es später erneut.");
}

const mitToken = (name, daten) => api(name, { p_token: localStorage.getItem(TOKEN), ...daten });

// Führt eine Aktion aus, sperrt solange den Knopf und lädt danach den aktuellen Stand.
async function aktion(knopf, tun, erfolg) {
  knopf.disabled = true;
  try {
    let fehler;
    try {
      await tun();
    } catch (e) {
      fehler = e;
    }
    if (localStorage.getItem(TOKEN)) {
      try {
        await laden();
      } catch (e) {
        fehler ??= e;
      }
    }
    if (fehler) melde(fehler.message, true);
    else melde(erfolg || "");
  } finally {
    knopf.disabled = false;
  }
}

function knopf(text, klasse, tun, erfolg, frage) {
  const b = el("button", { type: "button", className: klasse, textContent: text });
  b.addEventListener("click", () => {
    if (!frage || confirm(frage)) aktion(b, tun, erfolg);
  });
  return b;
}

function zeit(text) {
  const [j, m, t, h, min] = text.split(/[-T:]/).map(Number);
  return new Date(j, m - 1, t, h, min).toLocaleString("de-DE", {
    weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit",
  }) + " Uhr";
}

function zeigeLogin() {
  localStorage.removeItem(TOKEN);
  bearbeiteteFahrt = null;
  $("app").hidden = $("logout").hidden = true;
  $("codes").hidden = true;
  $("codes").replaceChildren();
  $("fahrten").replaceChildren();
  $("personen").replaceChildren();
  $("voll").replaceChildren();
  $("login").hidden = false;
}

function fahrtKarte(f, admin) {
  const frei = Math.max(0, f.plaetze - f.belegt);
  const karte = el("article", { className: "karte" + (f.vorbei ? " vorbei" : "") },
    el("h3", { textContent: f.titel }),
    el("p", { textContent: `Abfahrt: ${zeit(f.abfahrt)}` }));
  if (f.treffpunkt) karte.append(el("p", { textContent: `Treffpunkt: ${f.treffpunkt}` }));
  karte.append(
    el("p", { textContent: f.offen ? `Anmelden bis: ${zeit(f.anmeldeschluss)}` : "Anmeldung geschlossen" }),
    el("p", {
      className: "plaetze" + (frei ? "" : " ist-voll"),
      textContent: frei ? `${frei} von ${f.plaetze} Plätzen frei` : `Alle ${f.plaetze} Plätze belegt`,
    }));

  const aktionen = el("div", { className: "aktionen" });
  if (admin) {
    const liste = el("ul", { className: "liste" });
    f.teilnehmer.forEach((p) => liste.append(el("li", {}, el("span", { textContent: p.name }),
      knopf("Austragen", "link-button", () => mitToken("admin_austragen", { p_fahrt: f.id, p_person: p.id }),
        `${p.name} wurde ausgetragen.`, `${p.name} aus dieser Fahrt austragen?`))));
    karte.append(liste);
    const aendern = el("button", { type: "button", className: "link-button", textContent: "Bearbeiten" });
    aendern.addEventListener("click", () => bearbeiten(f));
    aktionen.append(aendern, knopf("Löschen", "link-button", async () => {
      await mitToken("admin_fahrt_loeschen", { p_id: f.id });
      if (bearbeiteteFahrt === f.id) bearbeiten(null);
    }, "Fahrt gelöscht.", `"${f.titel}" mit allen Anmeldungen löschen?`));
  } else if (f.dabei) {
    aktionen.append(el("strong", { textContent: "✓ Du bist dabei" }));
    if (f.offen) aktionen.append(knopf("Von der Fahrt abmelden", "button button-outline",
      () => mitToken("abmelden", { p_fahrt: f.id }), "Du bist abgemeldet.", "Deinen Platz wirklich freigeben?"));
  } else if (f.offen && frei) {
    aktionen.append(knopf("Ich fahre mit", "button button-primary",
      () => mitToken("anmelden", { p_fahrt: f.id }), "Du bist dabei!"));
  }
  if (aktionen.childNodes.length) karte.append(aktionen);
  return karte;
}

async function laden() {
  const d = await mitToken("uebersicht");
  $("login").hidden = true;
  $("app").hidden = $("logout").hidden = false;
  $("hallo").textContent = `Hallo ${d.name}` + (d.admin ? " · Admin" : "");
  $("admin").hidden = !d.admin;

  const sortiert = [...d.fahrten.filter((f) => !f.vorbei), ...d.fahrten.filter((f) => f.vorbei).reverse()];
  $("fahrten").replaceChildren(...sortiert.map((f) => fahrtKarte(f, d.admin)));
  if (!sortiert.length) $("fahrten").append(el("p", { className: "karte", textContent: "Zurzeit ist keine Fahrt geplant." }));

  const volle = d.admin ? d.fahrten.filter((f) => !f.vorbei && f.belegt >= f.plaetze) : [];
  $("voll").replaceChildren(...volle.map((f) =>
    el("p", { className: "voll-hinweis", textContent: `Voll: ${f.titel}, ${zeit(f.abfahrt)}` })));
  document.title = (volle.length ? `(${volle.length} voll) ` : "") + "Vor Ort - SommerTours2027";

  $("personen").replaceChildren(...(d.personen || []).map((p) => el("li", {},
    el("span", { textContent: `${p.name} (${p.fahrten} ${p.fahrten === 1 ? "Fahrt" : "Fahrten"})` }),
    el("span", {},
      knopf("Neuer Code", "link-button", async () => zeigeCodes(await mitToken("admin_neuer_code", { p_person: p.id })),
        "Neuer Code erstellt.", `Neuen Code für ${p.name} erstellen? Der alte gilt dann nicht mehr.`),
      knopf("Löschen", "link-button", () => mitToken("admin_person_loeschen", { p_person: p.id }),
        `${p.name} wurde gelöscht.`, `${p.name} mit allen Anmeldungen löschen?`)))));
}

function zeigeCodes(liste) {
  const text = liste.map((p) => `${p.name}: ${p.code}`).join("\n");
  const kopieren = el("button", { type: "button", className: "button button-outline", textContent: "Kopieren" });
  kopieren.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(text);
      kopieren.textContent = "Kopiert";
    } catch {
      melde("Kopieren ging nicht. Bitte markiere die Codes von Hand.", true);
    }
  });
  $("codes").replaceChildren(el("h3", { textContent: "Neue Codes" }),
    el("p", { textContent: "Bitte jetzt notieren, sie werden nur dieses eine Mal angezeigt." }),
    el("p", { className: "codes-text", textContent: text }), kopieren);
  $("codes").hidden = false;
}

function bearbeiten(f) {
  const form = $("fahrt-form");
  bearbeiteteFahrt = f?.id ?? null;
  form.reset();
  if (f) for (const n of ["titel", "abfahrt", "anmeldeschluss", "treffpunkt", "plaetze"]) form.elements[n].value = f[n];
  $("fahrt-titel").textContent = f ? "Fahrt bearbeiten" : "Neue Fahrt";
  $("fahrt-abbrechen").hidden = !f;
  if (f) form.scrollIntoView({ behavior: "smooth" });
}

function beiAbsenden(id, tun, erfolg) {
  $(id).addEventListener("submit", (event) => {
    event.preventDefault();
    const form = event.currentTarget;
    aktion(form.querySelector("[type=submit]"), () => tun(Object.fromEntries(new FormData(form)), form), erfolg);
  });
}

beiAbsenden("login-form", async (d, form) => {
  const { token } = await api("login", { p_name: d.name, p_code: d.code });
  localStorage.setItem(TOKEN, token);
  form.reset();
});

beiAbsenden("fahrt-form", async (d) => {
  await mitToken("admin_fahrt_speichern", {
    p_id: bearbeiteteFahrt, p_titel: d.titel, p_abfahrt: d.abfahrt, p_anmeldeschluss: d.anmeldeschluss,
    p_treffpunkt: d.treffpunkt, p_plaetze: Number(d.plaetze),
  });
  bearbeiten(null);
}, "Fahrt gespeichert.");

beiAbsenden("personen-form", async (d, form) => {
  zeigeCodes(await mitToken("admin_personen_anlegen", { p_namen: d.namen.split(/\r?\n/) }));
  form.reset();
}, "Angelegt. Die Codes stehen unter „Jugendliche“.");

$("fahrt-abbrechen").addEventListener("click", () => bearbeiten(null));
$("logout").addEventListener("click", async () => {
  mitToken("logout").catch(() => {});
  zeigeLogin();
  melde("");
});

// Im Hintergrund aktuell halten, damit freie Plätze und Voll-Meldungen stimmen
setInterval(() => {
  if (!document.hidden && localStorage.getItem(TOKEN) && !document.querySelector(".portal button:disabled")) {
    laden().catch(() => {});
  }
}, 30000);

if (!config?.url || !config?.key) {
  melde("Das Portal wird gerade eingerichtet. Schau bald wieder vorbei!");
  clearTimeout(meldungTimer);
} else if (localStorage.getItem(TOKEN)) {
  laden().catch((e) => {
    if ($("app").hidden) $("login").hidden = false;
    melde(e.message, true);
  });
} else {
  zeigeLogin();
}
