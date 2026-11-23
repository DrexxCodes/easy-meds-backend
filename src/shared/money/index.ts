// Money is integer kobo everywhere. Percentages are integer basis points.
export function bpsOf(amountKobo: number, bps: number): number {
  return Math.round((amountKobo * bps) / 10_000);
}

export function feeKobo(amountKobo: number, bps: number, flatKobo: number): number {
  return bpsOf(amountKobo, bps) + flatKobo;
}
