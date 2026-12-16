SET sql_safe_updates = 0;
set @partition = '${partitionNum}';

SET @vitals_encounter = (SELECT encounter_type_id FROM encounter_type WHERE uuid = '4fb47712-34a6-40d2-8ed3-e153abbd25b7');
SET @vitals_ncd = (SELECT encounter_type_id FROM encounter_type WHERE uuid = '2fd151a2-fbef-43e3-b82d-c3f70f1d7333');

DROP TEMPORARY TABLE IF EXISTS temp_vitals;
CREATE TEMPORARY TABLE temp_vitals
(
    all_vitals_id		int(11) PRIMARY KEY AUTO_INCREMENT,
	patient_id			int(11),
	emr_id          	VARCHAR(25),
    encounter_id		int(11),
    visit_id			int(11),
    encounter_location_id	int(11),
    encounter_location	varchar(255),
    encounter_datetime	datetime,
    provider_id	int(11),
    provider 	VARCHAR(255),
    date_entered		datetime,
    creator				int(11),
    user_entered		varchar(255),
    height				double,
    weight				double,
    temperature			double,
    heart_rate			double,
    respiratory_rate	double,
    bp_systolic			double,
    bp_diastolic		double,
    o2_saturation		double,
    muac_mm				double,
    fasting_glucose     double,
    random_glucose      double,
    chief_complaint		text,
    index_asc			int,
    index_desc			int
    );
   
insert into temp_vitals(patient_id, encounter_id, visit_id, encounter_datetime, date_entered, creator, encounter_location_id)   
select e.patient_id,  e.encounter_id, e.visit_id, e.encounter_datetime, e.date_created, e.creator, e.location_id  from encounter e
where e.encounter_type in (@vitals_encounter, @vitals_ncd)
and e.voided = 0
order by e.encounter_id; -- all_vitals_id is output: number the rows in a stated order (P1)

create index temp_vitals_ei on temp_vitals(encounter_id);
create index temp_vitals_pi on temp_vitals(patient_id);
create index temp_vitals_li on temp_vitals(encounter_location_id);
create index temp_vitals_ci on temp_vitals(creator);

-- emr_id
DROP TEMPORARY TABLE IF EXISTS temp_identifiers;
CREATE TEMPORARY TABLE temp_identifiers
(
patient_id						INT(11),
emr_id							VARCHAR(25)
);

INSERT INTO temp_identifiers(patient_id)
select distinct patient_id from temp_vitals;

CREATE INDEX temp_identifiers_p ON temp_identifiers (patient_id);

-- each patient's preferred, latest non-voided primary identifier, as patient_identifier() picks it, from an
-- indexed copy of the identifiers rather than a lookup per patient (P6, P7)
set @primary_emr_id = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id);
DROP TEMPORARY TABLE IF EXISTS temp_vitals_identifier;
CREATE TEMPORARY TABLE temp_vitals_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_identifiers p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_identifiers t
set t.emr_id =
	(select i.identifier from temp_vitals_identifier i
	where i.patient_id = t.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_vitals tv 
inner join temp_identifiers ti on ti.patient_id = tv.patient_id
set tv.emr_id = ti.emr_id;

-- provider name
-- the encounter's first non-voided provider (lowest encounter_provider_id), as provider() picks it (P10)
DROP TEMPORARY TABLE IF EXISTS temp_first_provider;
CREATE TEMPORARY TABLE temp_first_provider (encounter_id int(11), encounter_provider_id int(11), index (encounter_id));
insert into temp_first_provider (encounter_id, encounter_provider_id)
select ep.encounter_id, min(ep.encounter_provider_id)
from encounter_provider ep
inner join temp_vitals t on t.encounter_id = ep.encounter_id
where ep.voided = 0
group by ep.encounter_id;

update temp_vitals tv
inner join temp_first_provider f on f.encounter_id = tv.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
set tv.provider_id = ep.provider_id ;

create index temp_vitals_pvi on temp_vitals(provider_id);

DROP TEMPORARY TABLE IF EXISTS temp_providers;
CREATE TEMPORARY TABLE temp_providers
(
provider_id						INT(11),
provider_name					VARCHAR(255)
);

INSERT INTO temp_providers(provider_id)
select distinct provider_id from temp_vitals tv;

-- each provider's preferred, latest non-voided name, as provider_name_from_provider_id() picks it: the providers'
-- names copied once, then picked per provider from the indexed copy (P6)
drop temporary table if exists temp_providers_name;
create temporary table temp_providers_name (index (provider_id, preferred, date_created, person_name_id))
select p.provider_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as provider_name
from provider p
inner join person_name pn on pn.person_id = p.person_id and pn.voided = 0
where p.provider_id in (select provider_id from temp_providers);
update temp_providers t
set t.provider_name =
	(select n.provider_name from temp_providers_name n
	where n.provider_id = t.provider_id
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

CREATE INDEX temp_providers_p ON temp_providers(provider_id);

update temp_vitals tv 
inner join temp_providers tp on tp.provider_id = tv.provider_id
set tv.provider = tp.provider_name;

-- location name
DROP TEMPORARY TABLE IF EXISTS temp_locations;
CREATE TEMPORARY TABLE temp_locations
(
location_id		INT(11),
location_name	VARCHAR(255)
);

INSERT INTO temp_locations(location_id)
select distinct encounter_location_id from temp_vitals tv;

update temp_locations t
inner join location l on l.location_id = t.location_id
set t.location_name = l.name;

CREATE INDEX temp_locations_l ON temp_locations (location_id);

update temp_vitals tv 
inner join temp_locations tl on tl.location_id = tv.encounter_location_id
set tv.encounter_location = tl.location_name;

-- user entered
DROP TEMPORARY TABLE IF EXISTS temp_creators;
CREATE TEMPORARY TABLE temp_creators
(
creator						INT(11),
user_entered				VARCHAR(255)
);

INSERT INTO temp_creators(creator)
select distinct creator from temp_vitals tv;

-- as username(), joined (P6)
update temp_creators t
inner join users u on u.user_id = t.creator
set t.user_entered = ifnull(u.username, u.system_id);

CREATE INDEX temp_creators_c ON temp_creators (creator);

update temp_vitals tv 
inner join temp_creators tc on tc.creator = tv.creator
set tv.user_entered = tc.user_entered;

-- ---------------------------
set @weight =  CONCEPT_FROM_MAPPING('PIH', '5089');
set @height =  CONCEPT_FROM_MAPPING('PIH', '5090');
set @temp =  CONCEPT_FROM_MAPPING('PIH', '5088');
set @hr =  CONCEPT_FROM_MAPPING('PIH', '5087');
set @rr =  CONCEPT_FROM_MAPPING('PIH', '5242');
set @bps =  CONCEPT_FROM_MAPPING('PIH', '5085');
set @bpd =  CONCEPT_FROM_MAPPING('PIH', '5086');
set @o2 =  CONCEPT_FROM_MAPPING('PIH', '5092');
set @muac =  CONCEPT_FROM_MAPPING('PIH', '7956');
set @cc =  CONCEPT_FROM_MAPPING('PIH', '10137');
set @random_glucose = CONCEPT_FROM_MAPPING('PIH','10535');
set @fasting_glucose = CONCEPT_FROM_MAPPING('PIH','10536');

DROP TEMPORARY TABLE IF EXISTS temp_obs;
create temporary table temp_obs 
select o.obs_id, o.voided ,o.obs_group_id , o.encounter_id, o.person_id, o.concept_id, o.value_coded, o.value_numeric, o.value_text,o.value_datetime, o.comments 
from obs o
inner join temp_vitals t on t.encounter_id = o.encounter_id
where o.voided = 0
and o.concept_id in (
@height,
@weight,
@temp,
@hr,
@rr,
@bps,
@bpd,
@o2,
@muac,
@cc,
@random_glucose,
@fasting_glucose
);

create index temp_obs_concept_id on temp_obs(encounter_id,concept_id);

-- each question's latest obs in the encounter (highest obs_id), so the UPDATEs below match one row (P10)
DROP TEMPORARY TABLE IF EXISTS temp_obs_latest;
create temporary table temp_obs_latest (obs_id int(11) primary key)
select max(obs_id) as obs_id from temp_obs group by encounter_id, concept_id;
   
-- weight   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id =@weight
SET weight = o.value_numeric;

-- height   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @height
SET height = o.value_numeric;

-- temp   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @temp
SET temperature = o.value_numeric;

-- hr   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @hr
SET heart_rate = o.value_numeric;

-- respiratory_rate   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @rr
SET respiratory_rate = o.value_numeric;

-- bp_systolic   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @bps 
SET bp_systolic = o.value_numeric;

-- bp_diastolic   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @bpd
SET bp_diastolic = o.value_numeric;

-- o2_saturation   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @o2
SET o2_saturation = o.value_numeric;

-- muac   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @muac
SET muac_mm = o.value_numeric;

-- fasting glucose
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @random_glucose
SET random_glucose = o.value_numeric;

-- random glucose
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @fasting_glucose
SET fasting_glucose = o.value_numeric;

-- chief_complaint   
UPDATE temp_vitals t
inner join temp_obs o ON t.encounter_id = o.encounter_id
inner join temp_obs_latest l on l.obs_id = o.obs_id
        AND o.concept_id = @cc 
SET chief_complaint = o.value_text;
 
select 
	all_vitals_id,
	concat(@partition,'-',patient_id) patient_id,
	emr_id ,
	concat(@partition,'-',encounter_id) encounter_id,
	concat(@partition,'-',visit_id) visit_id,
	encounter_location,
	encounter_datetime,
	provider,
	date_entered,
	user_entered,
	height,
	weight,
	temperature,
	heart_rate,
	respiratory_rate,
	bp_systolic,
	bp_diastolic,
	o2_saturation,
	muac_mm,
	random_glucose,
	fasting_glucose,
	chief_complaint,
	index_asc,
	index_desc
from temp_vitals;
