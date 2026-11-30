/*** PREREQUISITES !!

Table CASUSER.ORG_PART must be available before you run this program.
Either run program "S02E01-Sample-Partition-Explore.sas"
or run program "HIMYM_CreateData_org_part.sas", which creates the data in
WORK, and copy them to CASUSER.

You also need an active CAS session with libref CASUSER
(see S02E01, step 0a).
NOTE: Step 3f calls a dataSciencePilot action without LOADACTIONSET.
      This works only if the action set is already loaded in the session
      (S02E01, step 2g loads it).
*/


/*============================================================================
 3. MODIFY: missing indicators, imputation, feature engineering,
    customer segments, automatic feature engineering, variable lists
 ============================================================================*/

/* 3a. Missing-value indicators BEFORE imputing (missingness can be signal)  */
/*     NOTE: There is no indicator for DEMCLUSTER, DEMREG, PROMCLASS and      */
/*     DEMTVREG, although they are imputed in 3b.                             */
data casuser.org_m;
 set casuser.org_part;
 m_demaffl = missing(demaffl);
 m_demage = missing(demage);
 m_promtime = missing(promtime); /* PROMSPEND has no missing values */
 m_demgender = missing(demgender);
run;

/* 3b. Imputation with PROC VARIMPUTE: median for interval, mode for         */
/*     nominal inputs. New variables get the prefix IM_ (IM_DemAge,           */
/*     IM_DemGender, ...).                                                    */
/* (Caveat: imputation values are computed on ALL partitions here. For       */
/* production, learn the medians/modes on TRAIN only and apply them to the   */
/* other partitions.)                                                         */
proc varimpute data=casuser.org_m;
 input demaffl demage promspend promtime / ctech=median;
 input demcluster demgender demreg promclass demtvreg / ntech=mode;
 output out=casuser.org_imp copyvars=(_all_);
run;

/* 3c. Feature engineering in a CAS DATA step (runs in parallel on all rows) */
/*     - LOG_PROMSPEND : log transformation of the skewed PROMSPEND          */
/*     - AFFL_PER_AGE  : ratio (MAX(...,1) avoids division by zero)          */
/*     - SPEND_X_TIME  : interaction                                         */
/*     - AGE_GRP       : 4 age groups                                        */
data casuser.org_mod;
 length age_grp $8; /* long enough for "2: 30-49" */
 set casuser.org_imp;
 log_promspend = log(1 + im_promspend); /* skewed -> log */
 affl_per_age = im_demaffl / max(im_demage, 1); /* ratio */
 spend_x_time = im_promspend * im_promtime; /* interaction */
 if im_demage < 30 then age_grp = "1: <30";
 else if im_demage < 50 then age_grp = "2: 30-49";
 else if im_demage < 65 then age_grp = "3: 50-64";
 else age_grp = "4: 65+";
run;

/* 3d. Optional: quantile binning with PROC BINNING (adds BIN_IM_PromSpend;  */
/*     written to a separate table, ORG_BINNED, because the models below do  */
/*     not use it)                                                            */
proc binning data=casuser.org_mod numbin=5 method=quantile;
 input im_promspend;
 output out=casuser.org_binned copyvars=(_all_);
run;

/* 3e. Customer segments with k-means clustering (PROC KCLUS).               */
/* Unsupervised: the target is not used. We cluster the TRAIN rows, save     */
/* the model as an analytic store and let PROC ASTORE assign a segment to    */
/* every row of every partition.                                              */
/* 3e-1. Train k-means (max. 5 clusters) on the training partition          */
proc kclus data=casuser.org_mod(where=(_partind_=0)) standardize=std
 maxclusters=5 seed=12345;
 input im_demage im_demaffl im_promtime log_promspend / level=interval;
 savestate rstore=casuser.clus_store;
run;
/* 3e-2. Score all partitions with the saved analytic store                 */
proc astore;
 score data=casuser.org_mod rstore=casuser.clus_store out=casuser.org_seg
 copyvars=(_all_);
run;
/* 3e-3. Turn the cluster ID into a character variable SEGMENT (S1-S5).      */
/*       NOTE: This step overwrites CASUSER.ORG_MOD, which now also          */
/*       contains SEGMENT. Rerunning 3e-1 alone is therefore not the same    */
/*       as rerunning from 3c.                                               */
data casuser.org_mod;
 length segment $2;
 set casuser.org_seg;
 segment = cats('S', _cluster_id_);
 drop _cluster_id_ _distance_ _standardized_distance_;
run;

/* 3e-4. Do the segments say something about the target? Compare the        */
/*       TARGETBUY row percentages across segments (training data).          */
proc freqtab data=casuser.org_mod(where=(_partind_=0));
 tables segment*targetbuy / nocol nopercent;
run;

/* 3f. Automatic feature engineering with dataSciencePilot.featureMachine.   */
/* It explores the raw inputs, screens them, and builds transformations      */
/* (missing indicators, imputation, label encoding, ...). The recipe is      */
/* saved as an analytic store, so the SAME transformations can be applied    */
/* to validation, test and new data with PROC ASTORE.                        */
/* NOTE: This is an ALTERNATIVE to the manual steps 3a-3e: it starts from    */
/* the raw table ORG_PART, not from ORG_MOD. Its result (ORG_FM) is not used */
/* in the variable lists (3g) or in section 4.                               */
/* NOTE: No LOADACTIONSET here (see PREREQUISITES), and TABLE= has no        */
/* CASLIB=, so ORG_PART must be in the active caslib (CASUSER).              */
/* NOTE: Because of WHERE _PARTIND_=0, _PARTIND_ is always 0 in FM_TRAIN.    */
/* 3f-1. Learn the transformations on the training partition               */
proc cas;
 dataSciencePilot.featureMachine /
 table = {name="org_part", where="_partind_=0"},
 inputs = {"DemAffl","DemAge","PromSpend","PromTime","DemCluster",
 "DemGender","DemReg","DemTVReg","PromClass"},
 target = "targetbuy", event = "1",
 transformationOut = {name="fm_transformations", replace=true},
 featureOut = {name="fm_features", replace=true},
 saveState = {name="fm_state", replace=true},
 casOut = {name="fm_train", replace=true},
 copyVars = {"targetbuy","_partind_"};
quit;

/* 3f-2. What did the feature machine decide?                                */
proc print data=casuser.fm_features noobs; var name label; run;

/* 3f-3. Apply the saved recipe to all partitions                            */
proc astore;
 score data=casuser.org_part rstore=casuser.fm_state out=casuser.org_fm
 copyvars=(id targetbuy _partind_);
run;

/* 3g. Variable lists for the models (variables from 3a-3e in ORG_MOD)       */
/*     NOTE: The missing indicators M_* are numeric 0/1 variables but are    */
/*     treated as CLASS variables here.                                      */
%let int_all = im_demaffl im_demage im_promspend im_promtime
 log_promspend affl_per_age spend_x_time;
%let cls_all = im_demcluster im_demgender im_demreg im_promclass im_demtvreg
 age_grp segment m_demaffl m_demage m_promtime m_demgender;


/*============================================================================
 4. VARIABLE SELECTION
    (4a uses the training partition only; 4b uses training + validation)
 ============================================================================*/

/* 4a. Supervised selection with PROC VARREDUCE (max. 12 effects).           */
/*     The SELECTEDEFFECTS table is saved for 4c.                             */
proc varreduce data=casuser.org_mod(where=(_partind_=0));
 class &cls_all;
 reduce supervised targetbuy = &int_all &cls_all / maxeffects=12;
 ods output SelectedEffects = work.SelectedEffects;
run;

/* 4b. Comparison: LASSO logistic regression, trained on the training        */
/*     partition (_PARTIND_=0) and tuned on the validation partition (1).    */
/*     The test partition (2) is not used. The LASSO result is not stored    */
/*     in the macro variables of 4c.                                          */
proc logselect data=casuser.org_mod;
 class &cls_all;
 model targetbuy(event='1') = &int_all &cls_all;
 selection method=lasso(choose=validate);
 partition rolevar=_partind_(train='0' validate='1');
run;

/* 4c. Save the variables selected in 4a in macro variables                 */
/*     &SEL_CLS (class) and &SEL_INT (interval)                              */
/* NOTE: The second SELECT is missing the keyword BY ("separated " ") and    */
/* NOTE: Check that the TYPE values in WORK.SELECTEDEFFECTS are spelled     */
/* exactly "CLASS" and "INTERVAL". Otherwise the macro variables stay empty. */
proc sql noprint;
 select variable into :sel_cls separated by " " 
 from work.SelectedEffects where type = "CLASS";
 select variable into :sel_int separated by " " 
 from work.SelectedEffects where type = "INTERVAL";
quit;

%put &=sel_int;
%put &=sel_cls;

/* 4d. Manual alternative to 4c:                                             */
/* Carry the effects selected in 4a into the models.                         */
/* (Typed in by hand from the "Selected Effects" table of one run.)          */
/*%let sel_int = im_demage im_demaffl affl_per_age log_promspend;
*%let sel_cls = im_demgender m_demgender age_grp segment m_demage m_demaffl
 im_demtvreg im_demcluster;
 */
