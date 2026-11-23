export type SettingsRow = {
  id: string;
  version: number;
  buyer_fee_bps: number;
  buyer_fee_flat_kobo: string;
  withdrawal_fee_bps: number;
  withdrawal_fee_flat_kobo: string;
  delivery_fee_kobo: string;
  hold_hours: number;
  coins_per_naira: string;
  reserved_slugs: string[];
  created_at: Date;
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
