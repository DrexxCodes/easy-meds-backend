import { supabase } from "../../shared/supabase/client.js";
import { unwrap } from "../../shared/supabase/errors.js";

export type CartRow = {
  product_id: string;
  quantity: number;
  name: string;
  pack_description: string | null;
  price_kobo: number;
  stock: number;
  drug_class: "otc" | "prescription" | "controlled";
  eligible_for_points: boolean;
  wholesaler_id: string;
  business_name: string;
  store_slug: string;
  purchasable: boolean;
  image_key: string | null;
};

// "purchasable" is the single rule for whether a line may stay in a cart or be bought:
// active, in date, and sold by a verified wholesaler. (Defined once, in cart_lines_v.)
export async function cartRows(userId: string): Promise<CartRow[]> {
  return unwrap(await supabase.from("cart_lines_v").select("*").eq("user_id", userId).order("product_id")) as CartRow[];
}

export async function upsertItem(userId: string, productId: string, quantity: number) {
  unwrap(await supabase.from("cart_items").upsert({ user_id: userId, product_id: productId, quantity }, { onConflict: "user_id,product_id" }));
}

export async function removeItems(userId: string, productIds: string[]) {
  unwrap(await supabase.from("cart_items").delete().eq("user_id", userId).in("product_id", productIds));
}

export async function clearCart(userId: string) {
  unwrap(await supabase.from("cart_items").delete().eq("user_id", userId));
}
