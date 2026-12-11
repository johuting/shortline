// Shared by every page: the Supabase client and small helpers.
const db = supabase.createClient(SHORTLINE.url, SHORTLINE.anonKey);
const ICON = { Barber: "💈", Salon: "💇", Clinic: "🩺", Pharmacy: "💊", Restaurant: "🍽️", "Food truck": "🌮", Cafe: "☕", "Repair shop": "📱", Bank: "🏦", "Government office": "🏛️", "Car service": "🚗", Other: "🏪" };
const TYPES = Object.keys(ICON);
const $ = (id) => document.getElementById(id);
const qs = (k) => new URLSearchParams(location.search).get(k);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const level = (m) => m <= 10 ? "g" : m <= 25 ? "a" : "r";
function toast(msg) { const t = $("toast"); if (!t) return; t.textContent = msg; t.classList.add("show"); clearTimeout(t._h); t._h = setTimeout(() => t.classList.remove("show"), 2800); }
// Run fn at most once per `ms`, trailing, so a burst of changes means one refetch
function debounce(fn, ms) { let h; return (...a) => { clearTimeout(h); h = setTimeout(() => fn(...a), ms); }; }

// "09:00:00" -> "9:00"
const hhmm = (t) => t ? String(t).slice(0, 5).replace(/^0/, "") : "";
// Today's date where the businesses are
const todayLabel = () => new Date().toLocaleDateString("en-CA", { timeZone: "America/Toronto", weekday: "short", day: "numeric", month: "short" });
// Open right now, judged in Toronto time (handles hours past midnight)
function openNow(p) {
  const now = new Date().toLocaleTimeString("en-GB", { timeZone: p.tz || "America/Toronto", hour: "2-digit", minute: "2-digit", hour12: false });
  const o = String(p.opens).slice(0, 5), c = String(p.closes).slice(0, 5);
  return c > o ? now >= o && now < c : now >= o || now < c;
}
