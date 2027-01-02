- `ServicePhaseEdit` reads the equipment of each bus from one index per edit instead of
  scanning every line and load for every service. Its results are unchanged. On a
  synthetic network with 1500 three-phase services, a collapse of all of them took
  less than 0.5 s instead of 7.5 s (January 2027, Apple silicon).
