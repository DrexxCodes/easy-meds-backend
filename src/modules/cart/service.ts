import { conflict, notFound } from "../../shared/errors/app-error.js";
import { assetUrl } from "../../shared/storage/product-images.js";
import { findPublicById } from "../catalog/repo.js";
import { cartRows, clearCart, removeItems, updateNote, upsertItem, type CartRow } from "./repo.js";

export type CartLine = {
  productId: string;
  name: string;
  packDescription: string | null;
  drugClass: CartRow["drug_class"];
  unitPriceKobo: number;
  quantity: number;
  stock: number;
  lineTotalKobo: number;
  insufficientStock: boolean;
  image: string | null;
  // What the buyer wants the seller to know about this item. Goes with the order.
  note: string | null;
};

export type CartView = {
  groups: { wholesaler: { id: string; name: string; slug: string }; items: CartLine[]; subtotalKobo: number }[];
  subtotalKobo: number;
  itemCount: number;
  removed: { name: string; reason: string }[];
};

const toLine = (r: CartRow): CartLine => ({
  productId: r.product_id,
  name: r.name,
  packDescription: r.pack_description,
  drugClass: r.drug_class,
  unitPriceKobo: Number(r.price_kobo),
  quantity: r.quantity,
  stock: r.stock,
  lineTotalKobo: Number(r.price_kobo) * r.quantity,
  insufficientStock: r.quantity > r.stock,
  image: r.image_key ? assetUrl(r.image_key) : null,
  note: r.note,
});

// Lines that can no longer be bought (seller suspended or unverified, product removed or expired)
// are dropped here and reported once, so the buyer sees why they vanished.
export async function getCart(userId: string): Promise<CartView> {
  const rows = await cartRows(userId);
  const gone = rows.filter((r) => !r.purchasable);
  if (gone.length) await removeItems(userId, gone.map((r) => r.product_id));

  const groups = new Map<string, CartView["groups"][number]>();
  for (const r of rows.filter((x) => x.purchasable)) {
    const g = groups.get(r.wholesaler_id) ?? { wholesaler: { id: r.wholesaler_id, name: r.business_name, slug: r.store_slug }, items: [], subtotalKobo: 0 };
    const line = toLine(r);
    g.items.push(line);
    g.subtotalKobo += line.lineTotalKobo;
    groups.set(r.wholesaler_id, g);
  }
  const list = [...groups.values()];
  return {
    groups: list,
    subtotalKobo: list.reduce((n, g) => n + g.subtotalKobo, 0),
    itemCount: list.reduce((n, g) => n + g.items.reduce((m, i) => m + i.quantity, 0), 0),
    removed: gone.map((r) => ({ name: r.name, reason: "This item is no longer available" })),
  };
}

export async function setItem(userId: string, productId: string, quantity: number) {
  if (quantity === 0) {
    await removeItems(userId, [productId]);
    return;
  }
  const product = await findPublicById(productId);
  if (!product) throw notFound("This product is not available");
  if (quantity > product.stock) {
    throw conflict(product.stock === 0 ? "This product is out of stock" : `Only ${product.stock} left in stock`, "insufficient_stock", { available: product.stock });
  }
  await upsertItem(userId, productId, quantity);
}

export const emptyCart = (userId: string) => clearCart(userId);

// An empty note clears it. Only a line that is in the cart can carry one.
export async function setNote(userId: string, productId: string, note: string | null) {
  if (!(await updateNote(userId, productId, note ? note : null))) throw notFound("That item is not in your cart");
}
