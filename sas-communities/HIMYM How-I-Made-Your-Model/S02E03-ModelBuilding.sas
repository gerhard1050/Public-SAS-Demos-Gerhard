/*** PREREQUISITES !!

The following must be available before you run this program:
 - Table CASUSER.ORG_MOD        (S02E02, steps 3a-3e)
 - Table CASUSER.ORG_FM         (S02E02, step 3f; needed for 5f only)
 - Macro variables &SEL_INT and &SEL_CLS (S02E02, step 4c or 4d)
 - Macro variable  &INT_RAW              (S02E01, step 2.0; needed for 6)

Either run the programs
 S02E01-Sample-Partition-Explore.sas
 S02E02-FeatureEngineering.sas
or run program 
    "HIMYM_CreateData_org_mod.sas" 
    "HIMYM_CreateData_org_fm.sas" 
to create the data in WORK
and copy them to CASUSER.



NOTE: Steps 6a and 6b use these variables by name, so they must be in
&SEL_INT / &SEL_CLS (or in &INT_RAW / DEMGENDER):
IM_DEMAGE, AFFL_PER_AGE, IM_DEMGENDER, SEGMENT, DEMAGE, DEMAFFL, PROMSPEND.
*/


/*============================================================================
 0. SETUP for this program
 ============================================================================*/

/* 0a. Temporary files for the generated score code.                         */
/*     NOTE: TEMP files are deleted when the SAS session ends. Section 8     */
/*     (separate program) must run in the SAME session.                      */
filename treecode temp;
filename logcode temp;


/* 0b. Variables built automatically by the feature machine (S02E02, 3f),    */
/*     used in 5f.                                                            */
/*     NOTE: The names are typed in by hand from CASUSER.FM_FEATURES of one  */
/*     run. Check them against FM_FEATURES if the data or the inputs change. */
/*     (DEMREG is not in the list, presumably dropped by the screening.)     */
%let fm_int = cpy_int_med_imp_PromSpend;
%let fm_cls = cpy_nom_miss_lev_lab_DemAffl cpy_nom_miss_lev_lab_DemAge
 miss_ind_DemAge cpy_nom_miss_lev_lab_PromTime
 cpy_nom_miss_lev_lab_DemCluster cpy_nom_miss_lev_lab_DemGender
 miss_ind_DemGender 
 cpy_nom_miss_lev_lab_DemTVReg cpy_nom_mode_imp_lab_PromClass; 


/*============================================================================
 5. MODEL (all in CAS)
    Steps 5a-5g train on the training partition (_PartInd_=0) and use the
    validation partition (_PartInd_=1): for pruning (5a), for choosing the
    LASSO step (5b) and for fit statistics (5c-5g).
    5h (Super Learner) uses cross-validation on the training rows instead
    of a PARTITION statement.
    The test partition (_PartInd_=2) is not used for training.
 ============================================================================*/

/* 5a. Decision tree. CODE writes DATA step scoring code, which is used     */
/*     right below and again in section 8.                                   */
proc treesplit data=casuser.org_mod maxdepth=8;
 input &sel_int / level=interval;
 input &sel_cls / level=nominal;
 target targetbuy / level=nominal;
 partition rolevar=_partind_(train='0' validate='1');
 grow entropy;
 prune costcomplexity;
 code file=treecode;
run;

/* Activate the line below to see the included score code in the log.      */
*options source2;
/* Tree predictions come from the generated DATA step code (all partitions) */
data casuser.score_tree;
 set casuser.org_mod(keep=id targetbuy _partind_ &sel_int &sel_cls);
 %include treecode;
run;


/* 5b. Logistic regression (LASSO-regularised; the LASSO step is chosen on  */
/*     the validation partition). Writes score code (LOGCODE), scored data  */
/*     (prediction in P_TARGETBUY1) and an analytic store.                  */
proc logselect data=casuser.org_mod;
 class &sel_cls;
 model targetbuy(event='1') = &sel_int &sel_cls;
 selection method=lasso(choose=validate);
 partition rolevar=_partind_(train='0' validate='1');
 code file=logcode;
 output out=casuser.score_logit copyvars=(ID targetbuy _partind_) pred=p_targetbuy1;
 savestate rstore=casuser.logit_store;
run;


/* 5c. Random forest (200 trees, max. depth 12)                              */
proc forest data=casuser.org_mod ntrees=200 maxdepth=12 seed=12345;
 input &sel_int / level=interval;
 input &sel_cls / level=nominal;
 target targetbuy / level=nominal;
 partition rolevar=_partind_(train='0' validate='1');
 output out=casuser.score_forest copyvars=(ID targetbuy _partind_);
 savestate rstore=casuser.forest_store;
run;


/* 5d. Gradient boosting (300 trees, learning rate 0.05, 60% sampling,       */
/*     max. depth 5)                                                          */
proc gradboost data=casuser.org_mod ntrees=300 learningrate=0.05 samplingrate=0.6
 maxdepth=5 seed=12345;
 input &sel_int / level=interval;
 input &sel_cls / level=nominal;
 target targetbuy / level=nominal;
 partition rolevar=_partind_(train='0' validate='1');
 output out=casuser.score_gb copyvars=(ID targetbuy _partind_);
 savestate rstore=casuser.gb_store;
run;


/* 5e. Gradient boosting with AUTOTUNE: a genetic algorithm searches the     */
/* hyper-parameters (learning rate, depth, sampling rate, L1/L2, bins)       */
/* and minimises the average squared error on the validation partition.      */
/* NOTE: The AUTOTUNE statement is commented out (asterisk). As the code     */
/* stands, this step trains a gradient boosting model with DEFAULT settings, */
/* NOT a tuned one. Remove the asterisk to activate autotuning (can take    */
/* up to MAXTIME=300 seconds).                                               */
proc gradboost data=casuser.org_mod seed=12345;
 input &sel_int / level=interval;
 input &sel_cls / level=nominal;
 target targetbuy / level=nominal;
 partition rolevar=_partind_(train='0' validate='1');
 *autotune maxevals=30 maxtime=300 objective=ase;
 output out=casuser.score_gbtune copyvars=(ID targetbuy _partind_);
 savestate rstore=casuser.gbtune_store(replace=yes);
run;


/* 5f. Gradient boosting on the variables built by the feature machine       */
/*     (S02E02, 3f), with the same settings as 5d.                           */
/* A fair question: how good are automatically engineered features?         */
/* NOTE: Uses table ORG_FM and the lists &FM_INT / &FM_CLS (0b).             */
/* NOTE: Unlike 5b-5e, no analytic store is saved (no SAVESTATE), so this   */
/* model cannot be applied to new data later.                                */
proc gradboost data=casuser.org_fm ntrees=300 learningrate=0.05 samplingrate=0.6
 maxdepth=5 seed=12345;
 input &fm_int / level=interval;
 input &fm_cls / level=nominal;
 target targetbuy / level=nominal;
 partition rolevar=_partind_(train='0' validate='1');
 output out=casuser.score_fmgb copyvars=(ID targetbuy _partind_);
run;


/* 5g. Neural network (multilayer perceptron, 1 hidden layer, 10 neurons).   */
/* Neural nets need standardised inputs (STANDARDIZE=STD) and dislike heavy  */
/* tails (hence LOG_PROMSPEND instead of PROMSPEND).                         */
/* NOTE: This holds only if &SEL_INT contains LOG_PROMSPEND and not          */
/* IM_PROMSPEND; it depends on the selection in S02E02 (4c/4d).              */
/* NOTE: The model is saved with OUTMODEL= (NN_MODEL), not as an analytic    */
/* store like 5b-5e.                                                          */
proc nnet data=casuser.org_mod standardize=std;
 input &sel_int / level=interval;
 input &sel_cls / level=nominal;
 target targetbuy / level=nominal;
 architecture mlp;
 hidden 10;
 train outmodel=casuser.nn_model seed=12345;
 optimization algorithm=lbfgs maxiters=200 regl2=0.01;
 partition rolevar=_partind_(train='0' validate='1');
 output out=casuser.score_nnet copyvars=(ID targetbuy _partind_);
run;


/* 5h. SUPER LEARNER: an ensemble of 5 base learners (some of them, forest   */
/* and gradient boosting, are ensembles themselves). Each base learner is    */
/* cross-validated (3 folds), then a meta-learner finds the best convex      */
/* combination of their predictions.                                          */
/* PROC SUPERLEARNER trains on all rows that have a target and scores all    */
/* rows, so we hide the target outside the training partition (TB_TRAIN is  */
/* missing for _PARTIND_=1 and 2) and keep the real TARGETBUY for the        */
/* assessment.                                                                */
/* 5h-1. Target for training only                                            */
data casuser.org_sl;
 set casuser.org_mod;
 if _partind_=0 then tb_train = targetbuy;
run;
/* 5h-2. Train and score the Super Learner                                   */
proc superlearner data=casuser.org_sl seed=12345;
 target tb_train / level=nominal;
 input &sel_int / level=interval;
 input &sel_cls / level=nominal;
 baselearner 'logit' logselect;
 baselearner 'tree' treesplit(maxdepth=8);
 baselearner 'forest' forest(ntrees=100 maxdepth=12);
 baselearner 'gboost' gradboost(ntrees=150 learningrate=0.05 maxdepth=5);
 baselearner 'nnet' nnet(hidden(8));
 crossvalidation kfold=3;
 output out=casuser.score_sl_raw copyvars=(ID targetbuy _partind_);
run;
/* 5h-3. PROC SUPERLEARNER predicts the probability of the FIRST level       */
/* (TB_TRAIN=0), so convert it to P_TARGETBUY1 (same name as in 5b).         */
/* NOTE: Check in SCORE_SL_RAW that the prediction column is really named    */
/* P_TB_TRAIN0.                                                               */
data casuser.score_sl;
 set casuser.score_sl_raw;
 p_targetbuy1 = 1 - p_tb_train0;
run;


/*============================================================================
 6. COMPUTE-SERVER TOOLS ON A SAMPLE: PROC LOGISTIC + ROC, MI + MIANALYZE
    PROC LOGISTIC, MI and MIANALYZE run on the compute server, so we
    download a stratified 50% sample of the modeling table. (With the full
    original table you would take a much smaller percentage.)
 ============================================================================*/

/* 6.0 Stratified 50% sample (by TARGETBUY) from all partitions, then        */
/*     download it to WORK.                                                   */
/*     (ID in COPYVARS= is redundant, because _ALL_ already contains it.)    */
proc partition data=casuser.org_mod samppct=50 seed=99;
 by targetbuy;
 output out=casuser.org_small copyvars=(ID _all_);
run;

/* MI (6b) needs the raw, NOT imputed variables (&INT_RAW, DEMGENDER).       */
/* They are still in ORG_MOD (copied along from ORG_PART in S02E02).         */
/* NOTE: DEMGENDER is kept but not used in 6b.                               */
data work.small;
 set casuser.org_small(keep=ID targetbuy _partind_ &int_raw demgender
 &sel_int &sel_cls);
run;


/* 6a. PROC LOGISTIC with ROC statements, ROC comparison and scoring         */
/* 6a-1. Fit on the training rows; compare the AUC of the full model with   */
/*       the model 'Without gender'.                                         */
/*       The two lines with an asterisk are an earlier version of the model  */
/*       that also used IM_DEMAFFL (inactive).                               */
ods graphics on;
proc logistic data=work.small(where=(_partind_=0)) outmodel=work.logistic_model
 plots(only maxpoints=none)=roc;
 class im_demgender segment / param=ref;
 *model targetbuy(event='1') = im_demage im_demaffl affl_per_age
 im_demgender segment ;
 *roc 'Without gender' im_demage im_demaffl affl_per_age segment;
 model targetbuy(event='1') = im_demage affl_per_age
 im_demgender segment ;
 roc 'Without gender' im_demage affl_per_age segment;
 roccontrast reference('Without gender') / estimate; /* compare AUCs */
run;

/* 6a-2. Apply the saved model to the validation rows (AUC on new data,     */
/*       ROC points)                                                          */
proc logistic inmodel=work.logistic_model;
 score data=work.small(where=(_partind_=1
 )) out=work.small_val_scored
 outroc=work.roc_val fitstat;
run;


/* 6b. Multiple imputation on the training rows: 10 completed data sets     */
/*     using FCS (fully conditional specification)                           */
/* NOTE: PROMSPEND has no missing values (see S02E02, 3a), so it is not      */
/* actually imputed; it only serves as a predictor for the other variables. */
/* 6b-1. Impute                                                               */
proc mi data=work.small(where=(_partind_=0)) nimpute=10 seed=2025 out=work.mi_out;
 var demage demaffl promspend targetbuy;
 fcs nbiter=20 reg(demage demaffl promspend);
run;

/* 6b-2. One logistic regression per imputed data set ...                   */
ods exclude all; /* 10 identical-looking outputs: hide */
ods output ParameterEstimates=work.mi_parms;
proc logistic data=work.mi_out;
 by _imputation_;
 model targetbuy(event='1') = demage demaffl promspend;
run;
ods exclude none;

/* 6b-3. ... and combine them with Rubin's rules                             */
proc mianalyze parms=work.mi_parms;
 modeleffects Intercept demage demaffl promspend;
run;
