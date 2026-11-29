import { AppError, badRequest, conflict, notFound } from "../../shared/errors/app-error.js";
import { appCode, appDetail } from "../../shared/supabase/errors.js";

// Turns what the inventory SQL functions raise into the answer the API gives. Anything else is rethrown untouched.
export function inventoryError(err: unknown): never {
  const code = appCode(err);
  const make: Record<string, () => AppError> = {
    not_found: () => notFound("Product not found"),
    no_change: () => badRequest("Nothing has changed", "no_change"),
    bad_mode: () => badRequest("Choose to add stock or to set the total", "bad_mode"),
    bad_quantity: () => badRequest("Enter a whole number of units", "bad_quantity"),
    stock_too_high: () => badRequest("That is more stock than the system can hold", "stock_too_high"),
    bad_price: () => badRequest("The selling price must be at least ₦1", "bad_price"),
    bad_cost: () => badRequest("Enter a cost price above zero", "bad_cost"),
    stock_below_zero: () => {
      const available = appDetail<{ available: number }>(err)?.available ?? 0;
      return conflict(`You only have ${available} in stock, so you cannot remove more than that`, "stock_below_zero", { available });
    },
  };
  const build = code ? make[code] : undefined;
  throw build ? build() : err;
}
