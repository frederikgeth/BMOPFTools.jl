#!/bin/zsh
# Rerun every table from the cache made by extract_corpus.jl. Usage: run_study.sh <julia project> <cache dir> <work dir>
P=${0:a:h}; J=(julia --project=$1 --startup-file=no); C=$2; W=$3; T=$P/tables; mkdir -p $W $T
B=(harrow-svc hackham-svc campbelltown-svc harrow-asis hackham-asis campbelltown-asis csiro enwl texas dsuite)
for b in $B; do ( $J $P/mutation_study.jl $C $b $W/mu_$b.csv 10 1; $J $P/mutation_study.jl $C $b $W/oos_$b.csv 10 101 ) 2>/dev/null & done; wait
i=0; for r in '^SAPN__[ghcn]' '^PROXY__[a-i]' '^PROXY__[j-z]|^SAPN__[abemopq]' '^(CSIRO|DSUITE|TX|REPO)' '^ENWL' '^FR' '^SAPN__[wk]' '^EV30'; do i=$((i+1)); $J $P/corpus_statistics.jl $C $W/cs_$i.csv "$r" & done; wait
( head -1 $W/cs_1.csv; for k in {1..8}; do tail -n +2 $W/cs_$k.csv; done ) > $W/corpus_all.csv
$J $P/analyze_mutations.jl $W $W/mu_*.csv & $J $P/final_rule.jl $T/final_rule.csv $W/oos_*.csv & $J $P/end_rules.jl $C > $T/end_rules.csv & wait
cp $W/negatives.csv $T/false_alarm_levels.csv; cp $W/detection.csv $T/detection_by_statistic.csv
for b in harrow-svc campbelltown-svc csiro texas; do $J $P/minimum_evidence.jl $C $b > $W/me_$b.csv 2>/dev/null & done; wait
( echo base,unit,load_buses,min_pairs,false_alarm,detection; cat $W/me_*.csv ) > $T/minimum_evidence.csv
$J $P/stack_profile.jl $C > $T/stack_profile.txt & $J $P/corpus_verdicts.jl $W/corpus_all.csv > $T/corpus_verdicts.txt & wait
# the reference share .06 was chosen from threshold_sweep.txt, so it is checked on a third set of seeds
for b in $B; do $J $P/mutation_study.jl $C $b $W/chk_$b.csv 10 201 2>/dev/null & done; wait
$J $P/threshold_sweep.jl $W/corpus_all.csv $W/oos_*.csv > $T/threshold_sweep.txt & $J $P/threshold_sweep.jl $W/corpus_all.csv $W/chk_*.csv > $T/threshold_check.txt & $J $P/final_rule.jl $T/final_rule_check.csv $W/chk_*.csv & wait
$J $P/area_sizes.jl $C > $T/area_sizes.txt
$J $P/random_expectation.jl $C > $T/random_expectation.txt
