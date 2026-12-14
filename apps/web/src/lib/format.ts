export const fmt = (n: number) => new Intl.NumberFormat('fr-HT').format(n).replace(/ | /g, ' ');
export const signed = (n: number) => (n > 0 ? '+' : n < 0 ? '−' : '') + fmt(Math.abs(n));
const MONTHS = ['jan.', 'fev.', 'mas', 'avr.', 'me', 'jen', 'jiy.', 'out', 'sept.', 'okt.', 'nov.', 'des.'];
export const shortDate = (iso: string) => { const d = new Date(iso); return `${d.getDate()} ${MONTHS[d.getMonth()]}`; };
export const goal = (mode: string, target: number) => (mode === 'pwen' ? `${target} pwen` : `${target} pati`);
export const FINISH_LABEL: Record<string, string> = { tonbe: 'Tonbe', doub: 'Tonbe ak doub', kabes: '2 KABÈS!', bloke: 'Bloke' };
export const LEDGER_LABEL: Record<string, string> = {
  stake: 'Miz sou tab', win: 'Match genyen', refund: 'Ranbousman', purchase: 'Acha', adjust: 'Ajisteman admin',
  demo: 'Token demo', withdrawal: 'Retrè',
};
