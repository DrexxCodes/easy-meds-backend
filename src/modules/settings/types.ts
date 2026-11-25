export type SettingsRow = {
  id: number;
  version: number;
  buyer_fee_bps: number;
  buyer_fee_flat_kobo: number;
  withdrawal_fee_bps: number;
  withdrawal_fee_flat_kobo: number;
  delivery_fee_kobo: number;
  hold_hours: number;
  coins_per_naira: number;
  reserved_slugs: string[];
  created_at: string;
};

export type Settings = {
  version: number;
  buyerFeeBps: number;
  buyerFeeFlatKobo: number;
  withdrawalFeeBps: number;
  withdrawalFeeFlatKobo: number;
  deliveryFeeKobo: number;
  holdHours: number;
  coinsPerNaira: number;
  reservedSlugs: string[];
};
