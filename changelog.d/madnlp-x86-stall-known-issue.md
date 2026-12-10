- Known issue: MadNLP can stop with `SLOW_PROGRESS` on a small Volt-var case
  under the softplus or hull droop encoding on x86_64 Linux, since the droop
  rows moved onto the power auxiliaries. The test assertion is skipped on that
  platform and reported as Broken until it is fixed (#681).
