/*******************************************************************************
Program:    build_tjc_medpar_opioid_cohort.sas
Purpose:    Build an admission-level Medicare cohort for evaluating post-discharge
            opioid prescribing and related outcomes around Joint Commission
            accreditation visit weeks.

Author:     Charlie Bray
Updated:    09/09/2025

Inputs:     MedPAR admissions, Part D enrollment, opioid PDE fills, MBSF
            beneficiary characteristics, TJC visit dates, AHA hospital
            characteristics, Elixhauser/history indicators, MedPAR payment and
            admission summaries, CMS DRG medical/surgical crosswalk, and
            secondary outcome files.

Outputs:    projint.TJC_databuild_admt_20250909
            projint.outstat_dschfwd_naive90_admt

Notes:      The active build aligns admissions to the nearest TJC visit week
            based on admission date. Commented archival code is retained for
            traceability but is not part of the active analysis path.
*******************************************************************************/

/*==============================================================================
  00. Project paths and libraries (REPLACE AS NEEDED)
==============================================================================*/

%let cms=/chda/data/cms57271_abj/sas/;
%let project=/chda/project/jena_opioids/chb7088/;
%let out=&project.load_save_general/output/;
%let interm=&project.load_save_general/intermediate/;
%let surgvaca=&project.surgeon_vaca_opioids/intermediate/;

libname opds "&surgvaca.sasdata";
libname medpar "&cms.medpar";
libname intermed "&interm.sasdata";
libname projint "&project.joint_comm_opioids/intermediate/sasdata";
libname intrmd2 "&interm.sasdata/all_ip_op_dx_history";
libname loadout "&project.load_save_general/output";

/*==============================================================================
  Cohort construction overview

  01. Load and harmonize MedPAR admissions, 2008-2018.
  02. Restrict to acute-care and critical-access hospitals using CCN digits 3-4.
  03. Restrict to beneficiaries in the 20% sample.
  04. Restrict to routine discharges.
  05. Merge Part D enrollment and continuous-enrollment indicators.
  06. Define opioid-naivety and post-discharge opioid fill outcomes.
  07. Merge MBSF beneficiary-year characteristics.
  08. Match admissions to TJC accreditation visit weeks by CCN.
  09. Exclude weekend admissions.
  10. Merge AHA hospital characteristics, Elixhauser/history indicators, and
      hospital payment/admission summaries.
  11. Deduplicate beneficiary-admission-discharge-CCN records.
  12. Exclude accreditation years after 2017.
  13. Restrict to admissions within +/-3 weeks of the TJC visit week.
==============================================================================*/

/*==============================================================================
  01. Load and harmonize MedPAR admissions, 2008-2018
==============================================================================*/
data medpar_08_18;
set intermed.medpar_08_18;
	CCN = PRVDRNUM;
	if CCN = "" then CCN = PRVDR_NUM;

/* Harmonize variable names that differ across MedPAR file years. */
	if MDCR_PMT_AMT = . then MDCR_PMT_AMT = PMT_AMT;
	admit_dt = ADMSNDT;
	if admit_dt = . then admit_dt = ADMSN_DT;
	disch_dt = DSCHRGDT;
	if disch_dt = . then disch_dt = DSCHRG_DT;
	BENE_DEATH_DT = BENE_DEATH_DT;
	if BENE_DEATH_DT = . then BENE_DEATH_DT = DEATHDT;
	surg_indic = SRGCL_PRCDR_IND_SW;
	if surg_indic = . then surg_indic = PRCDRSW;
	if BENE_ID = "" then BENE_ID = bene_id_20542;
	if DGNS_1_CD = "" then DGNS_1_CD = DGNSCD1;
	if SRGCL_PRCDR_1_CD = "" then SRGCL_PRCDR_1_CD = PRCDRCD1;
	
	if DSCHRG_DSTNTN_CD = "" then DSCHRG_DSTNTN_CD=DSTNTNCD;
	
	if INTRNL_USE_SMPL_SIZE_CD = "" then INTRNL_USE_SMPL_SIZE_CD=SMPLSIZE;
	
/* Identify routine discharges for the base cohort restriction. */
	routine_disch=0;
	if DSCHRG_DSTNTN_CD = "01" then routine_disch=1;
	sample_indic=0;
	if INTRNL_USE_SMPL_SIZE_CD in("0" "5") then sample_indic=1;
	
	year_admit = YEAR(admit_dt);
	
/* Classify acute-care and critical-access hospitals using digits 3-4 of the CCN. */
	prov34 = substr(CCN, 3, 2)*1;
    if prov34 < 10 or prov34 = 13 then acute_cah = 1; else acute_cah=0;
/* Optional diagnostic restriction: retain only acute-care/CAH admissions. */
run;

		proc freq data=medpar_08_18; table INTRNL_USE_SMPL_SIZE_CD; run;

	proc sql; create table all_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from medpar_08_18
	; quit;
	
	
	/* QC: Check acute-care/CAH status, routine discharge status, and discharge destination coding. */
	proc freq data=medpar_08_18; tables acute_cah routine_disch DSCHRG_DSTNTN_CD / missing; run;



/*==============================================================================
  02. Base cohort restriction: acute-care and critical-access hospitals
==============================================================================*/
	proc sql; create table all_ach_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from medpar_08_18
		where acute_cah=1; quit;


/*==============================================================================
  03. Base cohort restriction: 20% sample
==============================================================================*/
	proc sql; create table all_samp_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from medpar_08_18
		where acute_cah=1 and sample_indic=1; quit;


/*==============================================================================
  04. Base cohort restriction: routine discharges
==============================================================================*/
	proc sql; create table all_disch_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from medpar_08_18
		where acute_cah=1 and sample_indic=1 and routine_disch=1; quit;

/*==============================================================================
  05. Merge Part D enrollment and continuous-enrollment indicators
==============================================================================*/

data medpar_premerge; set medpar_08_18;
		where acute_cah=1 and sample_indic=1 and routine_disch=1; 
		year=YEAR(admit_dt);month=MONTH(admit_dt);
	run;
	

/* Sort admission records for beneficiary-year-month merge to Part D enrollment. */
	proc sort data=medpar_premerge;
		by BENE_ID descending year descending month; run; 					

		data intermed.medpar_opd_partd;
			merge medpar_premerge (in=x) intermed.partd_enrollment_clean_08_18 (in=y);
			by BENE_ID descending year descending month;
			if x and y;
		run;
		

/* Flag Part D enrollment in the month containing discharge + 7 days.
   This supports sensitivity checks requiring post-discharge drug coverage. */
	data intermed.medpar_opd_partd; set intermed.medpar_opd_partd;
		month_disch = month(disch_dt+7); year_disch = year(disch_dt+7); run;
	
	data partd_disch (keep=BENE_ID year_disch month_disch enrl_disch7); set intermed.partd_enrollment_clean_08_18;
		month_disch=month; year_disch=year; enrl_disch7=has_partd_contract; run;
	
		proc sort data=intermed.medpar_opd_partd;
			by BENE_ID descending year_disch descending month_disch; run;

		data intermed.medpar_opd_partd;
			merge intermed.medpar_opd_partd (in=a) partd_disch (in=b);
			by BENE_ID descending year_disch descending month_disch;
			if a and b; /* Retain beneficiaries with observed Part D enrollment records. */
			if a;
		run;

/* Flag Part D enrollment in the discharge month. */
		data intermed.medpar_opd_partd; set intermed.medpar_opd_partd;
			month_disch = month(disch_dt); year_disch = year(disch_dt);
		run;

		proc sort data=intermed.medpar_opd_partd;
			by BENE_ID descending year_disch descending month_disch; run;

		data partd_disch (rename=(enrl_disch7=enrl_disch)); set partd_disch;
			run;

		data intermed.medpar_opd_partd;
			merge intermed.medpar_opd_partd (in=a) partd_disch (in=b);
			by BENE_ID descending year_disch descending month_disch;
			if a;
		run;

			data intermed.medpar_opd_partd; set intermed.medpar_opd_partd;
				if enrl_disch=. then enrl_disch=0;
				if enrl_disch7=. then enrl_disch7=0;
			run;
	
/* QC: Summarize cohort size after Part D enrollment restrictions. */
	proc sql; create table all_partd_obs0 as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from intermed.medpar_opd_partd
		where has_3mths_cont_enrlmt=1 ;
	; quit;
	proc sql; create table all_partd_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from intermed.medpar_opd_partd
		where has_3mths_cont_enrlmt=1  and enrl_disch=1
		; quit;

/*==============================================================================
  06. Define opioid-naivety and post-discharge opioid fill outcomes
==============================================================================*/
	proc sql; create table fills_08_18 as select
		PDE_ID, BENE_ID, SRVC_DT, date_diff_lastfill, DAYS_SUPLY_NUM, MME_final, MME_final_per_day
		from opds.opioid_fills_08_18
		where year(SRVC_DT)>=2008 and year(SRVC_DT)<=(2018)
		order by BENE_ID, date_diff_lastfill
	;quit;

	data medpar_opd_naive0;
		merge intermed.medpar_opd_partd (in=x) fills_08_18 (in=y);
		by BENE_ID;			
		if x;
	run;				

	data intermed.medpar_opd_naive0; set medpar_opd_naive0;
/* Compute timing of opioid fills relative to admission and discharge. */
		fillgap=SRVC_DT-disch_dt;
		admtgap=admit_dt-SRVC_DT;
		fillgap2=SRVC_DT-admit_dt;
/* Identify prior opioid exposure before admission using 30- to 360-day lookback windows. */
		notnaive360 = (admtgap<361 and admtgap>0);
		notnaive270 = (admtgap<271 and admtgap>0);
		notnaive180 = (admtgap<181 and admtgap>0);
		notnaive90 = (admtgap<91 and admtgap>0);
		notnaive30 = (admtgap<31 and admtgap>0);
		notnaive60 = (admtgap<61 and admtgap>0);
/* Define post-discharge opioid fill outcomes for primary and sensitivity windows. */
		is_fill_longterm1 = (fillgap<=365 and fillgap>=30);
		is_fill_longterm_30_365 = (fillgap<=365 and fillgap>=30);
		is_fill_longterm_30_90 = (fillgap<=90 and fillgap>=30);
		is_fill_longterm_30_180 = (fillgap<=180 and fillgap>=30);
		is_fill_longterm_90_365 = (fillgap<=365 and fillgap>=90);
		
		los=disch_dt-admit_dt;
		is_filla7 = ((fillgap2-los)<=7 and fillgap2>=0);				

		month_admit=MONTH(admit_dt); week_admit=WEEK(admit_dt);
	run;

/* QC: Inspect fill timing and immediate post-discharge fill indicators. */
		proc freq data=intermed.medpar_opd_naive0; table fillgap2; run;
		proc freq data=intermed.medpar_opd_naive0; table is_filla7; run;


	proc sql; create table intermed.medpar_opd_naive
		as select distinct
		BENE_ID, CCN, year, month,
		admit_dt, disch_dt,
		year_admit, month_admit, week_admit, BENE_DEATH_DT, DRG_CD,
		MDCR_PMT_AMT,LOS_DAY_CNT,los, enrl_disch,enrl_disch7,
		has_3mths_cont_enrlmt, has_6mths_cont_enrlmt, has_1yr_cont_enrlmt,
		has_3mths_fwd_cont_enrlmt, has_6mths_fwd_cont_enrlmt, has_1yr_fwd_cont_enrlmt,
		
/* Aggregate primary opioid fill indicators to the admission level. */
		MAX(is_filla7) as is_filla7,
		MAX(is_fill_longterm1) as is_fill_longterm1,
		MAX(is_fill_longterm_30_90) as is_fill_longterm_30_90,
		MAX(is_fill_longterm_30_180) as is_fill_longterm_30_180,
		MAX(is_fill_longterm_90_365) as is_fill_longterm_90_365,
		MAX(notnaive360) as notnaive360,
		MAX(notnaive270) as notnaive270,
		MAX(notnaive180) as notnaive180,
		MAX(notnaive90) as notnaive90,
		MAX(notnaive60) as notnaive60,
		MAX(notnaive30) as notnaive30,
		
/* Aggregate MME and days-supply measures for post-discharge fill windows. */
		SUM(case when is_filla7=1 then MME_final else 0 end) as MMEa7,
		SUM(case when is_filla7=1 then DAYS_SUPLY_NUM else 0 end) as days_supplya7,
		SUM(case when is_fill_longterm1=1 then DAYS_SUPLY_NUM else 0 end) as days_supply_lt1,
		SUM(case when is_fill_longterm_90_365=1 then DAYS_SUPLY_NUM else 0 end) as days_supply_lt2
		
		from intermed.medpar_opd_naive0
		group by BENE_ID, CCN, year, month,
		admit_dt, disch_dt,
		year_admit, month_admit, week_admit, BENE_DEATH_DT, DRG_CD,
		MDCR_PMT_AMT,LOS_DAY_CNT,los, enrl_disch,enrl_disch7,
		has_3mths_cont_enrlmt, has_6mths_cont_enrlmt, has_1yr_cont_enrlmt,
		has_3mths_fwd_cont_enrlmt, has_6mths_fwd_cont_enrlmt, has_1yr_fwd_cont_enrlmt
		
		order by BENE_ID, admit_dt
	;quit;

	proc sql; create table all_naive_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
		from intermed.medpar_opd_naive
		where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;

	proc freq data=intermed.medpar_opd_naive; table notnaive90*is_filla7; run;


/*==============================================================================
  07. Merge MBSF beneficiary-year characteristics
==============================================================================*/
	proc sort data=intermed.medpar_opd_naive; by BENE_ID year; run;
	proc sort data=projint.mbsf_chars_08_18; by BENE_ID year; run;
	
	data intermed.medpar_opd_mbsf;
		merge intermed.medpar_opd_naive (in=a) projint.mbsf_chars_08_18 (in=b);
		by BENE_ID year;
		if a and b;
	run;

	proc sql; create table all_mbsf_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
		from intermed.medpar_opd_mbsf
		where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1
		; quit;

			/* QC: Compare cohort size before and after the MBSF merge. */
			proc sql; create table all_mbsf_obs0 as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
				from intermed.medpar_opd_naive
				where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1
				; quit;



/*==============================================================================
  08. Match admissions to TJC accreditation visit weeks by CCN
==============================================================================*/
	proc sort data=intermed.medpar_opd_mbsf; by CCN; run;	
	proc sort data=intermed.ccns_dates_clean_alldates; by CCN; run;

	proc sql; create table medpar_opd_tjc as select
		* from intermed.medpar_opd_mbsf as a inner join intermed.ccns_dates_clean_alldates as b
		on a.CCN=b.CCN
	;quit;
	
proc sql; create table medpar_opd_tjc0 as select
	BENE_ID, CCN, admit_dt, disch_dt, datescan,
	MIN(abs(datescan - admit_dt)) as min_time_to_accredvis,
	MIN(abs(datescan - disch_dt)) as min_time_to_accredvis2
	from medpar_opd_tjc
	group by BENE_ID, CCN, admit_dt, disch_dt
	order by BENE_ID, CCN, admit_dt, disch_dt
;quit;

proc sort data=medpar_opd_tjc; by BENE_ID CCN admit_dt disch_dt; run;
data intermed.medpar_flow_admt;
	merge medpar_opd_tjc (in=x) medpar_opd_tjc0 (in=y);
	by BENE_ID CCN admit_dt disch_dt;
	if x and y then _merge=3;
	if not x and y then _merge=2;
	if x and not y then _merge=1;
run;


/* Construct admission timing variables relative to the TJC visit week:
   - Monday of the visit week
   - days overlapping the visit week
   - percent of stay overlapping the visit week
   - relative admission week */

data intermed.medpar_flow_admit;
	set intermed.medpar_flow_admt;
	format admit_dt MMDDYY10. disch_dt MMDDYY10. datescan MMDDYY10.;
	where _merge=3;
	
/* Retain the nearest TJC visit week based on admission date. */
	if abs(datescan - admit_dt) = min_time_to_accredvis;
	
	dow_SAS = weekday(datescan);
	
	JCO_monday = datescan-(dow_SAS-2);   	/* Monday of the TJC visit week. */
	overlap = disch_dt-JCO_monday+1-MAX(0,disch_dt-datescan)-MAX(0,admit_dt-JCO_monday);
	pct_stay = overlap/(disch_dt - admit_dt + 1);
		if overlap<0 then overlap=0;			/* Truncate negative overlap values at zero. */
		if pct_stay<0 then pct_stay=0;
		
	week_accred = week(datescan, 'v');
	year_accred = year(datescan);
	
	rel_week = INTCK('WEEK', datescan, admit_dt);
	rel_week = FLOOR((admit_dt - JCO_monday)/7);
run;


/* ARCHIVED REFERENCE CODE: Discharge-date alignment alternative. */
/* data intermed.medpar_flow_disch; */
/* 	set intermed.medpar_flow_admt; */
/* 	format admit_dt MMDDYY10. disch_dt MMDDYY10. datescan MMDDYY10.; */
/* 	where _merge=3; */
/* 	 */
/* 	Retain the nearest TJC visit week based on discharge date. */
/* 	if abs(datescan - disch_dt) = min_time_to_accredvis2; */
/* 	 */
/* 	dow_SAS = weekday(datescan); */
/* 	 */
/*  	JCO_monday = datescan-(dow_SAS-2); */
/* 	overlap = disch_dt-JCO_monday+1-MAX(0,disch_dt-datescan)-MAX(0,admit_dt-JCO_monday); */
/* 	pct_stay = overlap/(disch_dt - admit_dt + 1); */
/*  		if overlap<0 then overlap=0; */
/* 		if pct_stay<0 then pct_stay=0; */
/* 		 */
/* 	week_accred = week(datescan, 'v'); */
/* 	year_accred = year(datescan); */
/* 	 */
/* 	rel_week = INTCK('WEEK', datescan, disch_dt); */
/* 	rel_week = FLOOR((disch_dt - JCO_monday)/7); */
/* run; */

	proc sql; create table all_tjc_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes 
		from intermed.medpar_flow_admit
		where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;


/*==============================================================================
  09. Exclude weekend admissions
==============================================================================*/
data medpar_flow_admt_wkdays;
	set intermed.medpar_flow_admit;
	where weekday(admit_dt) not in(1 7);
run;
data medpar_flow_admt_wkdays2;
	set intermed.medpar_flow_disch;
	where weekday(disch_dt) not in(1 7);
run;

	proc sql; create table weekday_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
		from medpar_flow_admt_wkdays
		where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;


/*==============================================================================
  10. Merge hospital characteristics, utilization summaries, and diagnosis history
==============================================================================*/
	proc sort data=medpar_flow_admt_wkdays;
		by BENE_ID; run;
	proc sort data=medpar_flow_admt_wkdays2;
		by BENE_ID; run;



/* Parameterized build for admission- or discharge-aligned cohorts.
   The active call at the end of the file uses admission-date alignment. */
%macro adm_disch(indic,num);

	data patient_chars_all;
		merge medpar_flow_admt_wkdays (in=a)
			intrmd2.ELIX_allIPOP_max_08_18 (in=b);
		by BENE_ID;
		if a;
		if a and b then elx_merge=1;			/* Beneficiary has matching Elixhauser/history indicators. */
		if a and not b then elx_merge=0;
	run;

	proc freq data=patient_chars_all; table elx_merge; title "elix merge";
		run; /* QC: Elixhauser/history merge rate. */
	
	data patient_chars_all;
		set patient_chars_all; where elx_merge=1; year=year_admit; run;

	proc sql; create table elix_obs as select count(*) as nobs from patient_chars_all
		where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;


	/* Classify teaching and major teaching hospitals using the 2011 AHA survey. */
	proc import datafile="&project./load_save_general/input/AHA_survey_extracts/aha_extract_2011.csv"
		replace out=aha2011; guessingrows=6000; run;
	
		proc sql; select
			quote(case when length(mcrnum)<6 then CATS("0",mcrnum) else mcrnum end)
			into :mcrnums_all separated by ' '
			from aha2011
			where mcrnum~="NA"
		;quit;
		
		proc sql; select
			quote(case when length(mcrnum)<6 then CATS("0",mcrnum) else mcrnum end)
			into :mcrnums_tch separated by ' '
			from aha2011
			where fteres/bdtot between 0.25 and 0.59999 and mcrnum~="NA"
		;quit;
		
		proc sql; select
			quote(case when length(mcrnum)<6 then CATS("0",mcrnum) else mcrnum end)
			into :mcrnums_tch_maj separated by ' '
			from aha2011
			where fteres/bdtot ge 0.6 and mcrnum~="NA"
		;quit;
	
	
	/* Add AHA hospital-list and teaching-intensity indicators. */
		data aha_all_merge;
			set patient_chars_all;
			in_aha = 0;
			in_aha_tch = 0;
			in_aha_tch_maj = 0;
			if CCN in(&mcrnums_all.) then in_aha = 1;
			if CCN in(&mcrnums_tch.) then in_aha_tch = 1;
			if CCN in(&mcrnums_tch_maj.) then in_aha_tch_maj = 1;
		run;
		
/* ARCHIVED QC: AHA merge and major-teaching distribution checks. */
/* 		proc freq data=aha_all_merge; */
/* 			table in_aha; run;  */
/* 		proc freq data=aha_all_merge; */
/* 			table in_aha_tch_maj*in_aha; run; */
	
		proc sql; create table aha_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
			from aha_all_merge
			where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;
	
	
	/* Prepare hospital-level Medicare payments and admission counts. */
	/* Create the CCN list used by the archived raw-MedPAR payment extraction code. */
	proc sql; select distinct quote(CCN) into :ccns separated by " " 
		from aha_all_merge
	;quit;

/* ARCHIVED REFERENCE CODE: Rebuild payment/admission inputs from raw annual MedPAR files.
   This code harmonizes provider-number fields that changed across MedPAR years. */
/* 	data medpar (rename=(ADMSNDT=admit_dt PRVDRNUM=CCN PMT_AMT=MDCR_PMT_AMT)); */
/* 		set medpar.medpar_all_file_2009 medpar.medpar_all_file_2010; */
/* 		if PRVDRNUM in(&ccns.); */
/* 		keep ADMSNDT PMT_AMT PRVDRNUM; */
/* 	run; */
/* 	data medpar1 (rename=(ADMSN_DT=admit_dt PRVDRNUM=CCN)); */
/* 		set medpar.medpar_all_file_2008; */
/* 		if PRVDRNUM in(&ccns.); */
/* 		keep ADMSN_DT MDCR_PMT_AMT PRVDRNUM; */
/* 	run; */
/* 	data medpar2 (rename=(ADMSN_DT=admit_dt PRVDR_NUM=CCN)); */
/* 		set medpar.medpar_all_file_2011 medpar.medpar_all_file_2012 */
/* 		medpar.medpar_all_file_2013 medpar.medpar_all_file_2014 */
/* 		medpar.medpar_all_file_2015 medpar.medpar_all_file_2016 */
/* 		medpar.medpar_all_file_2017 medpar.medpar_all_file_2018; */
/* 		if PRVDR_NUM in(&ccns.); */
/* 		keep ADMSN_DT MDCR_PMT_AMT PRVDR_NUM; */
/* 	run; */
/* 	 */
/* 	data projint.medpar_indiv_payments_&indic.; set medpar1 medpar medpar2; run; */
/* 	proc sort data=projint.medpar_indiv_payments_&indic.; by CCN admit_dt; run; */
	
	
	/* Merge MedPAR payment/admission summaries by CCN and admission date. */
	proc sql; create table mdpr_jco as select distinct CCN, admit_dt, rel_week
		from aha_all_merge
		group by CCN, admit_dt, rel_week
		order by CCN, admit_dt
	;quit;
	
		proc freq data=aha_all_merge; table year_admit; run;
	
	data mdpr_jco_pmt_admits_admt;
		merge mdpr_jco (in=x) projint.medpar_indiv_payments_admt (in=y);
		by CCN admit_dt;
		if x and y then _merge=3;
		if not x and y then _merge=2;
		if x and not y then _merge=1;
	run;
	
	data mdpr_jco_pmt_admits_admt; set mdpr_jco_pmt_admits_admt;
		year=YEAR(admit_dt);
	run;
	
		proc freq data=mdpr_jco_pmt_admits_admt; table _merge; run;
	
	data mdpr_jco_pmt_admits_admt (drop=_merge);
		set mdpr_jco_pmt_admits_admt;
		year_admit=YEAR(admit_dt);
		where _merge = 3;
	run;
	
	/* Collapse payments and admissions to the CCN/admission-date/relative-week level. */
	proc sql; create table pmt_admits_collapse as select
		CCN, admit_dt, rel_week,
		SUM(MDCR_PMT_AMT) as pmts,
		COUNT(*) as admits
		from mdpr_jco_pmt_admits_&indic.
		group by CCN, year_admit, rel_week
		order by CCN, admit_dt, rel_week
	;quit;
	
	
		proc sort data=aha_all_merge;
			by CCN admit_dt rel_week; run;
	
		data aha_all_merge_pmts;
			merge aha_all_merge (in=x)
				pmt_admits_collapse (in=y);
			by CCN admit_dt rel_week;
			if x and y then _merge=3;
			if not x and y then _merge=2;
			if x and not y then _merge=1;
		run;
	
		data aha_all_merge_pmts; set aha_all_merge_pmts; where _merge=3; run;
		proc sort data=aha_all_merge_pmts noduprecs; by BENE_ID year_accred; run;
	
		proc sql; create table mergedchar_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
			from aha_all_merge_pmts
			where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;
	
	
	/*==============================================================================
      11. Deduplicate beneficiary-admission-discharge-CCN records
    ==============================================================================*/
	proc sort data=aha_all_merge_pmts nodupkey out=TJC_databuild_&indic.;
		by BENE_ID admit_dt disch_dt CCN; run;
	
		proc sql; create table all_final_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
			from TJC_databuild_&indic.
			where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;

	/*==============================================================================
      12. Exclude accreditation years after 2017
    ==============================================================================*/
	data TJC_databuild_Excl18_&indic.;
		set TJC_databuild_&indic.;
		where year_accred<2018;
	run;

	proc sql; create table Excl18_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
		from TJC_databuild_Excl18_&indic.
		where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;


	/*==============================================================================
      13. Restrict to admissions within +/-3 weeks of the TJC visit week
    ==============================================================================*/
	data TJC_databuild_3Excl18_&indic.;
		set TJC_databuild_Excl18_&indic.;
		where abs(rel_week)<=3;
	run;
	
		proc sql; create table weeks3_obs as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
			from TJC_databuild_3Excl18_&indic.
			where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1; quit;
		proc sql; create table weeks3_obs0 as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
			from TJC_databuild_3Excl18_&indic.
			where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1 and rel_week~=0; quit;
		proc sql; create table weeks3_obs1 as select count(*) as nobs, COUNT(distinct BENE_ID) as benes
			from TJC_databuild_3Excl18_&indic.
			where notnaive90=0 and has_3mths_cont_enrlmt=1  and enrl_disch=1 and rel_week=0; quit;

	
	/* Output cohort selection statistics for the active build. */
	data projint.outstat_dschfwd_naive90_&indic.;
		set all_obs all_ach_obs all_samp_obs all_disch_obs all_partd_obs0 all_partd_obs
		all_naive_obs all_mbsf_obs all_tjc_obs weekday_obs elix_obs mergedchar_obs
		all_final_obs Excl18_obs weeks3_obs;
	run;

	/* TODO: Add cohort counts stratified by major teaching status if needed. */
/* 	data projint.outstat_dschfwd_naive90_&indic._Major; set ; */
/* 	run; */
/* 	data projint.outstat_dschfwd_naive90_&indic._NonMajor; set ; */
/* 	run; */

/*==============================================================================
  14. Add surgical-admission indicator and secondary outcomes
==============================================================================*/

/* Identify surgical admissions using the CMS DRG medical/surgical crosswalk. */
	proc import datafile="&project.joint_comm_opioids/input/DRG_medical_surgical_xwalk_CMS.csv"
		out=drgs replace;
	run;
	
	data drgs (rename=(DRG2=DRG) drop=ln);
		set drgs; where SurgicalFlag='P';
		
		DRG2=CATS(TRIM(put(DRG,BEST32.)));
		drop DRG;
		ln=length(DRG2);
		if length(DRG2)<2 then DRG2=CATS('00',DRG2);
		if length(DRG2)<3 then DRG2=CATS('0',DRG2);
	run;
	
	proc sql; select distinct CATS('"',DRG,'"') into
		:DRG_CDs separated by ' ' from drgs;
	quit;
	
	
	data TJC_databuild_&indic._20250909;
		set TJC_databuild_&indic.;
		is_surg = (DRG_CD in(&DRG_CDs.));
	run;
	
	
/* Load secondary outcome sources for abuse/OUD, poisoning, and opioid-related adverse events. */
	data opd_abuse_poisoning_combined;
		set loadout.opd_abuse_08_18 loadout.opd_poisoning_08_18;
		keep BENE_ID CLM_FROM_DT is_opd_abuse is_opd_pois;
	run;
	proc sort data=opd_abuse_poisoning_combined; by BENE_ID; run;
	
	data lt_measures; set loadout.carr9 loadout.carr10; run;
	data lt_measures;
		set lt_measures;
		keep BENE_ID CLM_FROM_DT desc;
	run;
	proc sort data=lt_measures; by BENE_ID; run;
	
	data lt_measures_mdpr (rename=(ADMSN_DT=ADMSN_DT_alt desc=desc_mdpr));
		set loadout.falls_fracs_poison_mdpr_08_18;
		keep BENE_ID ADMSN_DT desc;
	run;
	proc sort data=lt_measures_mdpr; by BENE_ID; run;


/* Merge secondary outcome sources to the finalized admission-level cohort. */

			data abuse_oud_merged (rename=(CLM_FROM_DT=CLM_FROM_DToud));
				merge TJC_databuild_&indic._20250909 (in=x) opd_abuse_poisoning_combined (in=y);
				by BENE_ID;
				if x and y then _m=3;
				if not x and y then _m=2;
				if x and not y then _m=1;
			run;
			
			data abuse_oud_merged; set abuse_oud_merged; where _m~=2; run;

			data abuse_oud_merged2 (drop=_m);
				merge abuse_oud_merged (in=x) lt_measures (in=y);
				by BENE_ID;
				if x and y then _m2=3;
				if not x and y then _m2=2;
				if x and not y then _m2=1;
			run;
			
			data abuse_oud_merged2; set abuse_oud_merged2; where _m2~=2; run;

			data abuse_oud_merged3 (drop=_m2);
				merge abuse_oud_merged2 (in=x) lt_measures_mdpr (in=y);
				by BENE_ID;
				if x and y then _m3=3;
				if not x and y then _m3=2;
				if x and not y then _m3=1;
			run;

			data abuse_oud_merged3; set abuse_oud_merged3; where _m3~=2; run;


			data abuse_oud_merged4;
				set abuse_oud_merged3;

				fillgap3=CLM_FROM_DToud-disch_dt;
				fillgap4=CLM_FROM_DT-disch_dt;
				fillgap5=ADMSN_DT_alt-disch_dt;
				
/* Define abuse/OUD and poisoning outcomes 30-365 days after discharge. */
				is_abuse_OUD = (fillgap3<=365 and fillgap3>=30);
				is_abuse = (fillgap3<=365 and fillgap3>=30 and is_opd_abuse=1);
				is_pois = (fillgap3<=365 and fillgap3>=30 and is_opd_pois=1);

				fracs = (fillgap4<=365 and fillgap4>=30 and FIND(desc,"fracs")>0);
				falls = (fillgap4<=365 and fillgap4>=30 and FIND(desc,"falls")>0);
				constip = (fillgap4<=365 and fillgap4>=30 and FIND(desc,"constip")>0);
				respfail = (fillgap4<=365 and fillgap4>=30 and FIND(desc,"respfail")>0);
				poisoning = (fillgap4<=365 and fillgap4>=30 and FIND(desc,"poisoning")>0);

				fracs30 = (fillgap4<=30 and fillgap4>=0 and FIND(desc,"fracs")>0);
				falls30 = (fillgap4<=30 and fillgap4>=0 and FIND(desc,"falls")>0);
				constip30 = (fillgap4<=30 and fillgap4>=0 and FIND(desc,"constip")>0);
				respfail30 = (fillgap4<=30 and fillgap4>=0 and FIND(desc,"respfail")>0);
				poisoning30 = (fillgap4<=30 and fillgap4>=0 and FIND(desc,"poisoning")>0);

				fracs_mdpr = (fillgap5<=365 and fillgap5>=30 and FIND(desc_mdpr,"fracs")>0);
				falls_mdpr = (fillgap5<=365 and fillgap5>=30 and FIND(desc_mdpr,"falls")>0);
				constip_mdpr = (fillgap5<=365 and fillgap5>=30 and FIND(desc_mdpr,"constip")>0);
				respfail_mdpr = (fillgap5<=365 and fillgap5>=30 and FIND(desc_mdpr,"respfail")>0);
				poisoning_mdpr = (fillgap5<=365 and fillgap5>=30 and FIND(desc_mdpr,"poisoning")>0);

				fracs_mdpr30 = (fillgap5<=30 and fillgap5>=0 and FIND(desc_mdpr,"fracs")>0);
				falls_mdpr30 = (fillgap5<=30 and fillgap5>=0 and FIND(desc_mdpr,"falls")>0);
				constip_mdpr30 = (fillgap5<=30 and fillgap5>=0 and FIND(desc_mdpr,"constip")>0);
				respfail_mdpr30 = (fillgap5<=30 and fillgap5>=0 and FIND(desc_mdpr,"respfail")>0);
				poisoning_mdpr30 = (fillgap5<=30 and fillgap5>=0 and FIND(desc_mdpr,"poisoning")>0);

				year_admit = year(admit_dt);
				month_admit = month(admit_dt);
				week_admit = week(admit_dt);
			run;
	

/* Collapse secondary outcomes to one record per beneficiary admission. */
			proc sql; create table projint.TJC_databuild_&indic._20250909
				as select distinct
				BENE_ID, CCN, year_accred, week_accred, year, month,
				admit_dt, disch_dt, rel_week,
				year_admit, month_admit, week_admit, DRG_CD,
				LOS_DAY_CNT, los, MDCR_PMT_AMT, admits,
				DUAL_ELGBL_MONS, datescan, JCO_monday, dow_SAS, overlap, pct_stay,
/* Surgical DRG indicator. */
				is_surg,
/* Enrollment and opioid-naivety fields. */
				has_3mths_cont_enrlmt, has_3mths_fwd_cont_enrlmt,
				has_6mths_cont_enrlmt, has_6mths_fwd_cont_enrlmt,
				has_1yr_cont_enrlmt, has_1yr_fwd_cont_enrlmt, enrl_disch, enrl_disch7,
/* Beneficiary clinical and demographic characteristics. */
				DIABETES,HYPERT,HYPERL,CHF,AMI,ATRIAL_FIB,CHRONICKIDNEY,COPD,
				STROKE_TIA,CANCER,ISCHEMICHEART,
				in_aha_tch_maj,
				BENE_RACE_CD, SEX_IDENT_CD, AGE_AT_END_REF_YR,			
/* Previously computed opioid-prescribing outcomes. */
				MMEa7, days_supplya7, days_supply_lt1, days_supply_lt2,
				notnaive360,notnaive270,notnaive180,notnaive30,notnaive60,notnaive90,
				is_filla7,is_fill_longterm1, is_fill_longterm_90_365,
				is_fill_longterm_30_90,is_fill_longterm_30_180,

/* Secondary adverse-event outcomes. */
				MAX(is_abuse_OUD) as is_abuse_OUD,
				MAX(is_pois) as is_pois,
				MAX(is_abuse) as is_abuse,
				MAX(fracs) as is_frac,
				MAX(falls) as is_fall,
				MAX(constip) as is_constip,
				MAX(respfail) as is_respfail,
				MAX(poisoning) as is_poisoning,
				MAX(fracs30) as is_frac30,
				MAX(falls30) as is_fall30,
				MAX(constip30) as is_constip30,
				MAX(respfail30) as is_respfail30,
				MAX(poisoning30) as is_poisoning30,

				MAX(fracs_mdpr) as is_frac_mdpr,
				MAX(falls_mdpr) as is_fall_mdpr,
				MAX(constip_mdpr) as is_constip_mdpr,
				MAX(respfail_mdpr) as is_respfail_mdpr,
				MAX(poisoning_mdpr) as is_poisoning_mdpr,
				MAX(fracs_mdpr30) as is_frac_mdpr30,
				MAX(falls_mdpr30) as is_fall_mdpr30,
				MAX(constip_mdpr30) as is_constip_mdpr30,
				MAX(respfail_mdpr30) as is_respfail_mdpr30,
				MAX(poisoning_mdpr30) as is_poisoning_mdpr30,
				MAX(BENE_DEATH_DT) as BENE_DEATH_DT
				
				
				from abuse_oud_merged4
				group by BENE_ID, CCN, year_accred, week_accred, year, month,
				admit_dt, disch_dt, rel_week,
				year_admit, month_admit, week_admit, DRG_CD,
				LOS_DAY_CNT, los, MDCR_PMT_AMT, admits, DUAL_ELGBL_MONS,
				datescan, JCO_monday, dow_SAS, overlap, pct_stay,
/* Enrollment and opioid-naivety fields. */
				has_3mths_cont_enrlmt, has_3mths_fwd_cont_enrlmt,
				has_6mths_cont_enrlmt, has_6mths_fwd_cont_enrlmt,
				has_1yr_cont_enrlmt, has_1yr_fwd_cont_enrlmt, enrl_disch, enrl_disch7,
/* Beneficiary clinical and demographic characteristics. */
				DIABETES,HYPERT,HYPERL,CHF,AMI,ATRIAL_FIB,CHRONICKIDNEY,COPD,
				STROKE_TIA,CANCER,ISCHEMICHEART,
				in_aha_tch_maj,
				BENE_RACE_CD, SEX_IDENT_CD, AGE_AT_END_REF_YR,
/* Previously computed opioid-prescribing outcomes. */
				MMEa7, days_supplya7, days_supply_lt1, days_supply_lt2,
				notnaive360,notnaive270,notnaive180,notnaive30,notnaive60,notnaive90,
				is_filla7,is_fill_longterm1,is_fill_longterm_90_365,
				is_fill_longterm_30_90,is_fill_longterm_30_180
				
				order by BENE_ID, admit_dt
			;quit;	


%mend;

/* ARCHIVED OPTION: Build discharge-date-aligned cohort. */
/* %adm_disch(disch,2); */
%adm_disch(admt,);

/* Create alternative long-term opioid-use definitions based on days-supply thresholds. */
			data projint.TJC_databuild_admt_20250909;
				set projint.TJC_databuild_admt_20250909;
				
				is_fill_longterm2=is_fill_longterm1;
				if days_supply_lt1<180 then do; 
					is_fill_longterm2=0;
				end;
				
				/* Sensitivity definition: long-term fills with at least 90 days supplied. */
				is_fill_longterm3=is_fill_longterm1;
				if days_supply_lt1<90 then do; 
					is_fill_longterm3=0;
				end;
				
				/* Sensitivity definition: 90-365 day fills with at least 90 days supplied. */
				is_fill_longterm4=is_fill_longterm_90_365;
				if days_supply_lt2<90 then do; 
					is_fill_longterm4=0;
				end;
				
			run;
			
			
			proc freq data=projint.tjc_databuild_admt_20250909; tables days_supply_lt1 days_supply_lt2; run; quit; 



