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
