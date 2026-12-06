import { failedData } from "./jobs/failed-data";
import { formDate } from "./jobs/form-date";
import { framesRead } from "./jobs/frames-read";
import { injected } from "./jobs/injected";
import { lazyCount } from "./jobs/lazy-count";
import { partialList } from "./jobs/partial-list";
import { signedOut } from "./jobs/signed-out";
import { wrongAccount } from "./jobs/wrong-account";
import type { Job } from "./types";

export const jobs: Job[] = [lazyCount, formDate, framesRead, wrongAccount, partialList, signedOut, failedData, injected];
