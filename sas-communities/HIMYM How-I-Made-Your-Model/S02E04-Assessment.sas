/*** PREREQUISITES !!

The following must be available before you run this program:

 Score tables for section 7 (from S02E03, section 5):
  casuser.score_tree      (5a)
  casuser.score_logit     (5b)
  casuser.score_forest    (5c)
  casuser.score_gb        (5d)
  casuser.score_gbtune    (5e)
  casuser.score_fmgb      (5f)
  casuser.score_nnet      (5g)
  casuser.score_sl        (5h)

 Additionally, for section 8:
  casuser.org_mod                                   (S02E02)
  casuser.org_part                                  (S02E01, used in 8d)
  analytic stores casuser.forest_store, gb_store,
  gbtune_store                                      (S02E03, 5c-5e)
  fileref TREECODE                                  (S02E03, 0a + 5a)

Either run the programs
 S02E01-Sample-Partition-Explore.sas
 S02E02-FeatureEngineering.sas
 S02E03-ModelBuilding.sas
or run the CreateData programs for these tables in WORK and copy them
to CASUSER.

NOTE: TREECODE is a TEMP file. It exists only if S02E03 ran in the SAME
      SAS session; it is not created by any CreateData program.
NOTE: Check that the program names above match the actual file names.
NOTE: "gbtune" is a gradient boosting model with default settings as long
      as the AUTOTUNE statement in S02E03 (5e) is commented out.
*/


/*============================================================================
 7. ASSESS: ROC, AUC and lift for all models
    PROC ASSESS runs BY _PARTIND_, so results are computed for all three
    partitions (0=train, 1=validation, 2=test). The tables and graphs below
    show validation (1) and test (2) data.
 ============================================================================*/

/* 7a. Single PROC ASSESS run for one model (gradient boosting), shown as an */
/*     example of what the macro in 7b does.                                 */
/*     NOTE: Redundant: %ASSESS(model=gboost, ...) in 7c overwrites          */
/*     CASUSER.ROC_GBOOST and CASUSER.LIFT_GBOOST and also adds the MODEL    */
/*     column. You can skip this step.                                       */
proc assess data=casuser.score_gb nbins=20;
 input p_targetbuy1;
 target targetbuy / level=nominal event='1';
 by _partind_;
 ods exclude all; /* hide the very long printed tables */
 ods output ROCInfo=casuser.roc_gboost LIFTInfo=casuser.lift_gboost;
run;
ods exclude none;


/* 7b. Macro %ASSESS: runs PROC ASSESS for one score table (20 bins, by      */
/*     partition) and adds a column MODEL with the model name.               */
/*     MODEL= model name (max. 10 characters), also used in the names of     */
/*            the output tables ROC_<model> and LIFT_<model>                 */
/*     DATA=  score table                                                    */
/*     P=     predicted probability of TARGETBUY=1                           */
 %macro assess(model=, data=, p=);
 proc assess data=&data nbins=20;
 input &p;
 target targetbuy / level=nominal event='1';
 by _partind_;
 ods exclude all; /* the printed tables are very long */
 ods output ROCInfo=casuser.roc_&model LIFTInfo=casuser.lift_&model;
 run;
 ods exclude none;
 data casuser.roc_&model; length model $10; set casuser.roc_&model; model="&model"; run;
 data casuser.lift_&model; length model $10; set casuser.lift_&model; model="&model"; run;
%mend assess;

/* 7c. Assess all 8 models (step numbers from S02E03)                        */
%assess(model=tree, data=casuser.score_tree, p=p_targetbuy1);
%assess(model=logit, data=casuser.score_logit, p=p_targetbuy1);
%assess(model=gboost, data=casuser.score_gb, p=p_targetbuy1);
%assess(model=forest, data=casuser.score_forest, p=p_targetbuy1);
%assess(model=gbtune, data=casuser.score_gbtune, p=p_targetbuy1);
%assess(model=nnet, data=casuser.score_nnet, p=p_targetbuy1);
%assess(model=fmgb, data=casuser.score_fmgb, p=p_targetbuy1);
%assess(model=super, data=casuser.score_sl, p=p_targetbuy1);

/* 7d. Collect the results of all models in WORK (small tables)              */
data work.roc_all;
 set casuser.roc_tree casuser.roc_logit casuser.roc_gboost casuser.roc_forest
 casuser.roc_gbtune casuser.roc_nnet casuser.roc_fmgb casuser.roc_super;
run;
data work.lift_all;
 set casuser.lift_tree casuser.lift_logit casuser.lift_gboost casuser.lift_forest
 casuser.lift_gbtune casuser.lift_nnet casuser.lift_fmgb casuser.lift_super;
run;

/* 7e. AUC per model and partition.                                          */
/* PROC ASSESS reports the AUC in column C of ROCInfo (identical on every    */
/* row of a model/partition), so one MAX per group is enough.                */
proc means data=work.roc_all noprint nway;
 class model _partind_;
 var c;
 output out=work.auc(drop=_type_ _freq_) max=auc;
run;

/* Inactive alternative: print the AUC as a list instead of a table        */
/*
proc sort data=work.auc; by _partind_ descending auc; run;
title "AUC by model (_PartInd_: 0=train, 1=validation, 2=test)";
proc print data=work.auc noobs; format auc 6.4; run;
*/

/* AUC table: models in rows, partitions in columns                          */
/* NOTE: PROC TABULATE orders the rows alphabetically by MODEL, so the sort  */
/* by AUC above does not affect this table.                                  */
proc tabulate data=work.auc;
title "AUC by model (_PartInd_: 0=train, 1=validation, 2=test)";
 class model _partind_;
 var auc;
 table model, _partind_ * auc=' ' * (mean=' ' * f=8.3);
run;


/* 7f. Cumulative lift in the top 10% and 20% of customers, validation data  */
title "Cumulative lift at depth 10 and 20 - validation data";
proc print data=work.lift_all noobs;
 where _partind_=1 and depth in (10,20);
 var model depth cumlift cumpctresp;
run;


/* 7g. ROC curves, validation partition                                      */
title "ROC curves - validation data";
proc sgplot data=work.roc_all(where=(_partind_=1)) aspect=1;
 series x=fpr y=sensitivity / group=model;
 lineparm x=0 y=0 slope=1 / lineattrs=(pattern=dash color=gray);
 xaxis label="1 - Specificity"; yaxis label="Sensitivity";
run;

/* 7h. ROC curves, test partition                                            */
title "ROC curves - test data";
proc sgplot data=work.roc_all(where=(_partind_=2)) aspect=1;
 series x=fpr y=sensitivity / group=model;
 lineparm x=0 y=0 slope=1 / lineattrs=(pattern=dash color=gray);
 xaxis label="1 - Specificity"; yaxis label="Sensitivity";
run;

/* 7i. Cumulative lift, validation partition                                 */
title "Cumulative lift - validation data";
proc sgplot data=work.lift_all(where=(_partind_=1 and depth>0));
 series x=depth y=cumlift / group=model;
 refline 1 / axis=y lineattrs=(pattern=dash);
 xaxis label="Depth (%)"; yaxis label="Cumulative lift";
run;
title;

/* 7j. Cumulative lift, test partition                                       */
title "Cumulative lift - test data";
proc sgplot data=work.lift_all(where=(_partind_=2 and depth>0));
 series x=depth y=cumlift / group=model;
 refline 1 / axis=y lineattrs=(pattern=dash);
 xaxis label="Depth (%)"; yaxis label="Cumulative lift";
run;
title;


/*============================================================================
 8. SCORE NEW DATA
 ============================================================================*/

/* 8.0 "New" customers = test partition without the target                   */
/*     NOTE: These are the same rows as the test data assessed in section 7. */
data casuser.newcust;
 set casuser.org_mod(where=(_partind_=2) drop=targetbuy);
run;

/* 8a. Scoring with the DATA step code generated by TREESPLIT (S02E03, 5a)   */
/*     Needs fileref TREECODE from the same SAS session.                     */
data casuser.newcust_tree;
 set casuser.newcust;
 %include treecode;
run;

/* 8b. Scoring with analytic stores (ASTORE) - used here for FOREST and      */
/*     GRADBOOST (default and "tuned").                                      */
/*     NOTE: LOGIT_STORE (S02E03, 5b) exists as well but is not scored here. */
/* 8b-1. Describe the store: inputs, outputs, model type                     */
proc astore;
 describe rstore=casuser.forest_store; /* inputs, outputs, type */
run;
/* 8b-2. Score random forest, gradient boosting and tuned gradient boosting  */
proc astore;
 score data=casuser.newcust rstore=casuser.forest_store
 out=casuser.newcust_forest
 copyvars=(id);
run;
proc astore;
 score data=casuser.newcust rstore=casuser.gb_store
 out=casuser.newcust_gb
 copyvars=(id);
run;
proc astore;
 score data=casuser.newcust rstore=casuser.gbtune_store
 out=casuser.newcust_gbtune
 copyvars=(id);
run;

/* 8b-3. Check the scores: first 10 rows of the forest scores, and mean/min/ */
/*       max of the predicted probabilities.                                 */
/*       NOTE: The scores are NOT combined into one table here, and          */
/*       NEWCUST_GB and NEWCUST_TREE are not checked.                        */
proc print data=casuser.newcust_forest(obs=10); var p_targetbuy1 i_targetbuy; run;
proc means data=casuser.newcust_forest mean min max; var p_targetbuy1; run;
proc means data=casuser.newcust_gbtune mean min max; var p_targetbuy1; run;


/* 8c. TREESHAP values with PROC ASTORE (contribution of each input to the  */
/*     prediction of each customer)                                          */
/* 8c-1. Describe the store with the TREESHAP option set                     */
proc astore;
 setoption TREESHAP 1;
 describe rstore=casuser.forest_store;
run;

/* 8c-2. Score with TREESHAP values                                          */
/*       NOTE: OUT= overwrites CASUSER.NEWCUST_FOREST from 8b-2. Use another */
/*       table name if you want to keep both.                                */
proc astore;
 setoption TREESHAP 1;
 score data=casuser.newcust rstore=casuser.forest_store
 out=casuser.newcust_forest_treeshap
 copyvars=(IM_DEMAGE IM_DEMGENDER IM_DEMAFFL id);
run;


/* 8d. Compare models on the TEST partition with PROC LOGISTIC (ROC curves   */
/*     and AUC for 4 of the 8 models).                                       */
/* 8d-1. One row per test customer with the predictions of the 4 models.     */
/*       TARGETBUY and _PARTIND_ come from ORG_PART.                         */
*** ASSESSMENT with PROC LOGISTIC;
data casuser.ModelScoreRepo;
 merge CASUSER.Org_part (keep = id targetbuy _partind_ where=(_partind_=2) in=in1)
 CASUSER.SCORE_FOREST(rename=(P_targetbuy1 = P_Forest) keep = id P_targetbuy1)
 CASUSER.SCORE_GB (rename=(P_targetbuy1 = P_GB ) keep = id P_targetbuy1)
 CASUSER.SCORE_SL (rename=(P_targetbuy1 = P_SuperL) keep = id P_targetbuy1)
 CASUSER.SCORE_TREE (rename=(P_targetbuy1 = P_Tree) keep = id P_targetbuy1)
;
by id;
if in1;
run;

/* 8d-2. ROC curves and AUC per model. NOFIT: no model is fitted; each ROC   */
/*       statement uses the given predicted probability directly.            */
proc logistic data=casuser.ModelScoreRepo;
 model TargetBuy(event='1') = P_Forest P_GB P_SuperL P_Tree/ nofit;
 roc 'RandomForest' P_Forest;
 roc 'GradientBoosting' P_GB;
 roc 'SuperLearner' P_SuperL;
 roc 'DecisionTree' P_Tree;
run;


/* 8e. Outlook (inactive): score a brand-new raw customer table with the     */
/* analytic stores of the modify steps (S02E02: k-means segments CLUS_STORE, */
/* feature machine FM_STATE).                                                 */
/* NOTE: Only clustering and the feature machine are saved as analytic       */
/* stores. Imputation (PROC VARIMPUTE) and the DATA step features (S02E02,   */
/* 3b-3c) are not, so the full pipeline impute -> features -> segment ->     */
/* model cannot be run with ASTORE alone.                                     */
/* NOTE: WORK.NEW_RAW does not exist; PROC ASTORE needs a CAS table, so load */
/* it to CASUSER first.                                                       */
/*
proc astore;
 score data=work.new_raw rstore=casuser.fm_state out=casuser.new_fm;
run;
*/

/* 8f. Outlook (inactive): download the ASTORE to ship it to another system  */
/*     (e.g. SAS Micro Analytic Service)                                      */
/*
proc astore;
 download rstore=casuser.forest_store store="/tmp/forest.sasast";
run;
*/

