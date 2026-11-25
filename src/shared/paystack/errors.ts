// Two very different ways a Paystack call can fail, because the right reaction is opposite.
//  - Rejected: Paystack answered and said no. Nothing was started, so it is safe to give up and return the money.
//  - Unreachable: no answer, a timeout or a server error. The transfer may or may not exist, so nothing is undone
//    until the reconcile job has asked Paystack what really happened.
export class PaystackRejectedError extends Error {
  constructor(message: string, public readonly httpStatus: number) {
    super(message);
  }
}

export class PaystackUnreachableError extends Error {}
