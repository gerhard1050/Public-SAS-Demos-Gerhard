/*============================================================================
 0. SETUP: CAS session, CAS library, data
    (The variable lists are defined at the start of section 2, see 2.0.)
 ============================================================================*/

/*** 0a. Task A - Start and verify your CAS session

If you have not started a CAS session yet, start one and assign the library:
 CAS cas1;
 libname casuser cas libref="casuser";

NOTE: Step 1a uses SESSREF=&_SESSREF_ and step 1b uses SESSREF=CAS1.
      Both point to the same session only if the session is named CAS1
      as shown above.
***/


/*** 0b. Task B - Provide the data
CHOOSE ONE OF THE 4 OPTIONS!

1: BIGORGANICS is already loaded into CAS --> go directly to "1. SAMPLE"
2: You work on Viya for Learners and library TUNDATA is available: submit
 data casuser.BIGORGANICS;
 set tundata.BIGORGANICS;
 run;
3: BIGORGANICS is not available yet --> run program
   "HIMYM_CreateData_BIGORGANICS.sas", then continue with option 4
   (or option 1 if that program already loads the table into CAS)
4: BIGORGANICS is in library WORK: submit
 data casuser.BIGORGANICS;
 set work.BIGORGANICS;
 run;
***/


/*============================================================================
 1. SAMPLE: duplicate check, de-duplication, stratified partitioning
    (train / validate / test) and a stratified 5% sample for quick
    exploration
 ============================================================================*/

/* 1a. Data check BEFORE splitting: does the table contain duplicates?       */
/* If copies of the same customer land in training AND validation data,      */
/* flexible models simply memorise them and every assessment is too good.    */
/* Compare N_ROWS with N_DISTINCT_PROFILES.                                   */
/* NOTE: DEMCLUSTERGROUP is not part of the profile here but is part of the  */
/* GROUP BY in 1b. Results are the same only if DEMCLUSTERGROUP is fully     */
/* determined by DEMCLUSTER.                                                  */
proc fedsql sessref=&_SESSREF_;
 select count(*) as n_rows, count(distinct id) as n_ids
 from casuser.bigorganics;
 select count(*) as n_distinct_profiles from
 (select distinct DemAffl, DemAge, DemCluster, DemGender, DemReg, DemTVReg,
 PromClass, PromSpend, PromTime, TargetBuy
 from casuser.bigorganics) a;
quit;

/* 1b. De-duplication                                                         */
/* BIGORGANICS holds every customer profile about 5 times (with new IDs).    */
/* Keep one row per profile; N_COPIES records how often it occurred.         */
/* NOTE: TARGETBUY is part of the GROUP BY. If the same profile occurs with  */
/* different target values, it is kept once per target value.               */
/* (The commented-out line below is an alternative session name: MYSESS.)  */

proc fedsql sessref=&_SESSREF_;
 create table casuser.organics {options replace=true} as
 select min(id) as id, DemAffl, DemAge, DemCluster, DemClusterGroup, DemGender,
 DemReg, DemTVReg, PromClass, PromSpend, PromTime, TargetBuy,
 max(TargetAmt) as TargetAmt, count(*) as n_copies
 from casuser.bigorganics
 group by DemAffl, DemAge, DemCluster, DemClusterGroup, DemGender,
 DemReg, DemTVReg, PromClass, PromSpend, PromTime, TargetBuy;
quit;

/* 1c. Partitioning: 30% validate (_PartInd_=1, SAMPPCT=),                   */
/*     10% test (_PartInd_=2, SAMPPCT2=), remaining 60% train (_PartInd_=0). */
/* BY TARGETBUY = stratified, so every partition keeps the event rate.       */
proc partition data=casuser.organics partind samppct=30 samppct2=10 seed=12345;
 by targetbuy;
 output out=casuser.org_part copyvars=(_all_);
run;

/* 1d. Check that the stratification worked: the TARGETBUY row percentages  */
/*     should be about the same in all three partitions.                     */
proc freqtab data=casuser.org_part;
 tables _partind_*targetbuy / nocol nopercent;
run;

/* 1e. Stratified 5% sample for graphics (used in 2d).                       */
/* Without the PARTIND option, PROC PARTITION writes only the sampled rows,  */
/* so it works as a plain stratified sampler.                                */
/* NOTE: The sample is drawn from ALL partitions of ORG_PART (train,         */
/* validate, test), but all other exploration steps use training data only   */
/* (_PARTIND_=0).                                                            */
proc partition data=casuser.org_part samppct=5 seed=4711;
 by targetbuy;
 output out=casuser.org_sample copyvars=(_all_);
run;


/*============================================================================
 2. EXPLORE (all steps on the training partition, _PARTIND_=0,
    except 2d, which uses the 5% sample from 1e)
 ============================================================================*/

/* 2.0 Variable lists: original input variables                              */
/* NOTE: DEMCLUSTERGROUP is not in &CLS_RAW, but it is used in 2g            */
/* (screenVariables).                                                         */
%let int_raw = DEMAFFL DEMAGE PROMSPEND PROMTIME;
%let cls_raw = DEMCLUSTER DEMGENDER DEMREG PROMCLASS DEMTVREG;


/* ---- Univariate profiling ------------------------------------------------ */

/* 2a. Interval inputs: mean, std, min, max, missing counts (training data)  */
proc mdsummary data=casuser.org_part(where=(_partind_=0));
 var &int_raw;
 output out=casuser.summary_int;
run;
proc print data=casuser.summary_int noobs; run;

/* 2b. Cardinality / missing profile of the inputs (&INT_RAW, &CLS_RAW)      */
/*     and the target                                                        */
proc cardinality data=casuser.org_part(where=(_partind_=0)) 
 maxlevels=254
 outcard=casuser.card;
 var &int_raw &cls_raw targetbuy;
run;
proc print data=casuser.card noobs;
 var _varname_ _more_ _nobs_ _nmiss_ _cardinality_;
run;

/* 2c. Target distribution by categorical inputs                             */
/* (FREQTAB needs one cross-table per variable; missing values are reported  */
/* below the table.)                                                         */
/* NOTE: DEMCLUSTER (in &CLS_RAW) is not cross-tabulated here.               */
proc freqtab data=casuser.org_part(where=(_partind_=0));
 tables demgender*targetbuy demreg*targetbuy promclass*targetbuy
 demtvreg*targetbuy / nocol nopercent;
run;

/* 2d. Graph the 5% sample from 1e with standard SAS graphics                */
/*     - DEMAGE distribution by TARGETBUY (histogram + kernel density)       */
/*     - Buy rate (mean of TARGETBUY) per PROMCLASS                          */
proc sgplot data=casuser.org_sample;
 histogram demage / group=targetbuy transparency=0.5;
 density demage / type=kernel group=targetbuy;
run;
proc sgplot data=casuser.org_sample;
 vbar promclass / response=targetbuy stat=mean;
 yaxis label="Buy rate";
run;


/* ---- Profiling the inputs against the target ----------------------------- */

/* 2e. Interval inputs: how do buyers (1) differ from non-buyers (0)?        */
/*     Statistics by TARGETBUY, then a compact N / mean table                */
proc mdsummary data=casuser.org_part(where=(_partind_=0));
 var &int_raw;
 groupby targetbuy;
 output out=casuser.sum_by_target;
run;
proc print data=casuser.sum_by_target noobs;
 var targetbuy _column_ _nobs_ _nmiss_ _mean_ _std_ _min_ _max_;
run;


proc tabulate data=casuser.sum_by_target;
 class _column_ targetbuy;
 var _nobs_ _mean_;
 table
 _column_ = 'Variable',
 targetbuy = 'TargetBuy' *
 (_nobs_ = 'N' * sum=' ' * f=comma12.
 _mean_ = 'Mean' * sum=' ' * f=comma12.1) ;
run;

/* 2f. Weight of evidence (WOE) and information value (IV) per interval      */
/*     input (&INT_RAW)                                                      */
/* 5 quantile bins; missing values get their own bin. IV ranks the inputs:  */
/* < 0.02 useless | 0.02-0.1 weak | 0.1-0.3 medium | > 0.3 strong            */
proc binning data=casuser.org_part(where=(_partind_=0)) numbin=5 method=quantile woe;
 input &int_raw;
 target targetbuy / event="1";
 ods output BinDetails=work.bin_details InfoValue=work.info_value;
run;
proc sort data=work.info_value; by descending iv; run;
title "Information value of the interval inputs (training data)";
proc print data=work.info_value noobs; run;
title "Weight of evidence per bin (positive = FEWER buyers than average)";
proc sgpanel data=work.bin_details(where=(binid ne .));
 panelby variable / columns=2;
 vbar binid / response=woe;
 rowaxis label="WOE";
run;
title;


/* ---- Automated profiling ------------------------------------------------- */

/* 2g. dataSciencePilot: automated profiling. There is no procedure for     */
/* these actions, so this is the one place where PROC CAS is needed.        */
/*  - exploreData        : statistics + quality ratings per variable        */
/*  - exploreCorrelation : mutual information of each input with TARGETBUY  */
/*  - screenVariables    : keep / remove recommendation                     */
/* NOTE: Input lists are hard-coded here instead of using &INT_RAW and       */
/* &CLS_RAW; only screenVariables includes DEMCLUSTERGROUP, and only         */
/* exploreCorrelation and screenVariables declare NOMINALS.                  */
/* NOTE: TABLE= has no CASLIB=; ORG_PART is found only if CASUSER is the     */
/* active caslib.                                                             */
proc cas;
 loadactionset "dataSciencePilot";

 dataSciencePilot.exploreData /
 table = {name="org_part", where="_partind_=0"},
 inputs = {"DemAffl","DemAge","PromSpend","PromTime","DemCluster",
 "DemGender","DemReg","DemTVReg","PromClass"},
 target = "targetbuy",
 casOut = {name="dsp_explore", replace=true};

 dataSciencePilot.exploreCorrelation /
 table = {name="org_part", where="_partind_=0"},
 inputs = {"DemAffl","DemAge","PromSpend","PromTime","DemCluster",
 "DemGender","DemReg","DemTVReg","PromClass"},
 nominals = {"DemCluster","DemGender","DemReg","DemTVReg","PromClass","targetbuy"},
 target = "targetbuy", event = "1",
 casOut = {name="dsp_corr", replace=true};

 dataSciencePilot.screenVariables /
 table = {name="org_part", where="_partind_=0"},
 inputs = {"DemAffl","DemAge","PromSpend","PromTime","DemCluster",
 "DemClusterGroup","DemGender","DemReg","DemTVReg","PromClass"},
 nominals = {"DemCluster","DemClusterGroup","DemGender","DemReg","DemTVReg",
 "PromClass","targetbuy"},
 target = "targetbuy",
 casOut = {name="dsp_screen", replace=true};
quit;

/* Results of 2g: profile, mutual-information ranking, screening advice     */
proc print data=casuser.dsp_explore noobs;
 var variable vartype n nmiss missrate cardinality;
run;
proc sort data=casuser.dsp_corr out=work.dsp_corr; by descending mi; run;
title "Mutual information with TARGETBUY (higher = more informative)";
proc print data=work.dsp_corr noobs; var firstvariable secondvariable type mi; run;
title "Screening recommendation";
proc print data=casuser.dsp_screen noobs; run;
title;
