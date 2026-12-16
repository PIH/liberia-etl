-- ---- All Encounters
set @partition = '${partitionNum}';
set @locale = GLOBAL_PROPERTY_VALUE('default_locale', 'en');

set @next_appt_date_concept_id = CONCEPT_FROM_MAPPING('PIH', 5096);
set @disposition_concept_id = concept_from_mapping('PIH','8620');

DROP temporary TABLE IF EXISTS temp_all_encounters;
create temporary table temp_all_encounters(
encounter_id       int,          
patient_id         int,           
visit_id           int,          
emr_id             varchar(50),  
encounter_type     varchar(50),  
encounter_type_uuid char(38),    -- (LIB-435)
encounter_type_id  int,       
provider_id        int(11),
provider           text,  
provider_role_id   int(11),
provider_role      varchar(255),
encounter_datetime datetime,     
location_id        int(11),      
encounter_location varchar(255), 
encounter_year     int,          
encounter_month    int,          
birthdate          date,         
datetime_entered   datetime,     
age_at_encounter   int,      
creator            int(11),
user_entered       varchar(50),  
next_appt_date     date,         
disposition        varchar(255), 
retrospective      boolean,      
entry_lag_hours    int,
new_patient        boolean,
users_modified     text,
dates_modified     text,
index_asc          int,           
index_desc         int           
);

insert into temp_all_encounters(encounter_id,patient_id, visit_id, encounter_type, encounter_type_uuid, encounter_type_id, encounter_datetime, location_id,
		encounter_year, encounter_month, datetime_entered, creator)
select e.encounter_id,
	e.patient_id,
	e.visit_id,
	et.name encounter_type,
	et.uuid encounter_type_uuid,
	e.encounter_type encounter_type_id,
	e.encounter_datetime,
	e.location_id,
	year(e.encounter_datetime) as encounter_year,
	month(e.encounter_datetime) as encounter_month,
	e.date_created,
	e.creator
from encounter e
left outer join encounter_type et on e.encounter_type =et.encounter_type_id 
WHERE e.voided =0;

create index temp_all_encounters_pi on temp_all_encounters(patient_id);
create index temp_all_encounters_ei on temp_all_encounters(encounter_id);

DROP TEMPORARY TABLE IF EXISTS temp_patient;
CREATE TEMPORARY TABLE temp_patient
(
patient_id      int(11),      
wellbody_emr_id varchar(50),  
kgh_emr_id      varchar(50),  
emr_id          varchar(50),
birthdate       date       
);
   
insert into temp_patient(patient_id)
select distinct patient_id from temp_all_encounters;

create index temp_patient_pi on temp_patient(patient_id);

-- emr_id: each patient's preferred, latest non-voided primary identifier, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6, P7)
set @primary_emr_id = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id);
DROP TEMPORARY TABLE IF EXISTS temp_patient_identifier;
CREATE TEMPORARY TABLE temp_patient_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_patient p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

UPDATE temp_patient p
SET p.emr_id =
	(select i.identifier from temp_patient_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

UPDATE temp_patient t 
inner join person p on p.person_id = t.patient_id
set t.birthdate = p.birthdate;

update temp_all_encounters t
inner join temp_patient p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id,
	t.birthdate = p.birthdate;
 	
-- the encounter's first non-voided provider (lowest encounter_provider_id), as provider() picks it (P10)
DROP TEMPORARY TABLE IF EXISTS temp_first_provider;
CREATE TEMPORARY TABLE temp_first_provider (encounter_id int(11), encounter_provider_id int(11), index (encounter_id));
insert into temp_first_provider (encounter_id, encounter_provider_id)
select ep.encounter_id, min(ep.encounter_provider_id)
from encounter_provider ep
inner join temp_all_encounters t on t.encounter_id = ep.encounter_id
where ep.voided = 0
group by ep.encounter_id;

update temp_all_encounters ae
inner join temp_first_provider f on f.encounter_id = ae.encounter_id
inner join encounter_provider ep on ep.encounter_provider_id = f.encounter_provider_id
set ae.provider_id = ep.provider_id;

create index temp_all_encounters_pvi on temp_all_encounters(provider_id);
create index temp_all_encounters_ci on temp_all_encounters(creator);
create index temp_all_encounters_li on temp_all_encounters(location_id);

-- provider name and role, user entered and location: looked up once per provider, user and location,
-- not for each encounter (P6)
DROP TEMPORARY TABLE IF EXISTS temp_encounter_providers;
CREATE TEMPORARY TABLE temp_encounter_providers (provider_id int(11) primary key, provider text, provider_role_id int(11), provider_role varchar(255));
insert into temp_encounter_providers (provider_id)
select distinct provider_id from temp_all_encounters where provider_id is not null;

-- each provider's preferred, latest non-voided name, as provider_name_from_provider_id() picks it: the providers'
-- names copied once, then picked per provider from the indexed copy (P6)
drop temporary table if exists temp_encounter_provider_names;
create temporary table temp_encounter_provider_names (index (provider_id, preferred, date_created, person_name_id))
select p.provider_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as provider_name
from provider p
inner join person_name pn on pn.person_id = p.person_id and pn.voided = 0
where p.provider_id in (select provider_id from temp_encounter_providers);
update temp_encounter_providers tp
set tp.provider =
	(select n.provider_name from temp_encounter_provider_names n
	where n.provider_id = tp.provider_id
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

-- provider_role_name() stays: it reads provider_role or providermanagement_provider_role, whichever exists,
-- which a join can't choose; it runs once per provider
UPDATE temp_encounter_providers tp
inner join provider p on p.provider_id = tp.provider_id
set tp.provider_role_id = p.provider_role_id,
	tp.provider_role = provider_role_name(p.provider_role_id);

UPDATE temp_all_encounters ae
inner join temp_encounter_providers tp on tp.provider_id = ae.provider_id
set ae.provider = tp.provider,
	ae.provider_role_id = tp.provider_role_id,
	ae.provider_role = tp.provider_role;

DROP TEMPORARY TABLE IF EXISTS temp_encounter_creators;
CREATE TEMPORARY TABLE temp_encounter_creators (creator int(11), user_entered varchar(50), index (creator));
insert into temp_encounter_creators (creator)
select distinct creator from temp_all_encounters;
-- as username(), joined (P6)
update temp_encounter_creators c
inner join users u on u.user_id = c.creator
set c.user_entered = ifnull(u.username, u.system_id);

UPDATE temp_all_encounters ae
inner join temp_encounter_creators c on c.creator = ae.creator
set ae.user_entered = c.user_entered;

UPDATE temp_all_encounters ae
inner join location l on l.location_id = ae.location_id
SET ae.encounter_location = l.name;

UPDATE temp_all_encounters ae 
SET age_at_encounter = TIMESTAMPDIFF(YEAR, birthdate, encounter_datetime);

-- get next appointment, disposition
DROP TEMPORARY TABLE IF EXISTS temp_obs;
CREATE TEMPORARY TABLE temp_obs
select obs_id, encounter_id, concept_id, value_coded, value_datetime
from obs
where concept_id in (@next_appt_date_concept_id, @disposition_concept_id)
  and voided = 0;

-- each question's latest answer in the encounter (highest obs_id), not the latest date or alphabetically last name
DROP TEMPORARY TABLE IF EXISTS temp_obs_latest;
CREATE TEMPORARY TABLE temp_obs_latest (obs_id int primary key)
select max(obs_id) as obs_id
from temp_obs
group by encounter_id, concept_id;

DROP TEMPORARY TABLE IF EXISTS temp_obs_collated;
CREATE TEMPORARY TABLE temp_obs_collated
select encounter_id,
max(case when concept_id = @next_appt_date_concept_id then value_datetime end) "next_appt_date",
max(case when concept_id = @disposition_concept_id then concept_name(value_coded, @locale) end) "disposition"
from temp_obs o
inner join temp_obs_latest l on l.obs_id = o.obs_id
group by encounter_id;

create index temp_obs_collated_ei on temp_obs_collated(encounter_id);

UPDATE temp_all_encounters t
inner join temp_obs_collated o on o.encounter_id = t.encounter_id
set t.next_appt_date = o.next_appt_date,
    t.disposition = o.disposition;

UPDATE temp_all_encounters t 
set retrospective = 
  -- entered more than 30 minutes after the encounter datetime (full datetime, so later-day entries count)
  IF(TIMESTAMPDIFF(SECOND, encounter_datetime, datetime_entered) > 1800,1,0);

UPDATE temp_all_encounters t 
set entry_lag_hours = TIMESTAMPDIFF(HOUR, encounter_datetime, datetime_entered)
where retrospective = 1;

-- new patient
drop temporary table if exists temp_all_encounters_dup;
create temporary table temp_all_encounters_dup
select encounter_id, patient_id, visit_id, encounter_datetime from temp_all_encounters;

create index temp_all_encounters_dup_c1 on temp_all_encounters_dup(patient_id);

update temp_all_encounters t 
set new_patient = 1 
where t.visit_id is not null 
and not exists 
	(select 1 from temp_all_encounters_dup d 
	where d.patient_id = t.patient_id 
	and (d.visit_id <> t.visit_id or d.visit_id is null) 
	and d.encounter_datetime < t.encounter_datetime);

update temp_all_encounters t 
set new_patient = 1 
where t.visit_id is  null 
and not exists 
	(select 1 from temp_all_encounters_dup d 
	where d.patient_id = t.patient_id 
	and d.encounter_datetime < t.encounter_datetime);


-- other modifiers: each encounter's obs creators (other than the encounter's) and dates, grouped once, with each
-- username looked up once per user rather than for each obs (P6)
drop temporary table if exists temp_other_modifier_obs;
create temporary table temp_other_modifier_obs (index (creator))
select o.encounter_id, o.creator, date(o.date_created) as date_modified
from obs o 
inner join temp_all_encounters t where t.encounter_id = o.encounter_id  and o.creator <> t.creator
and o.voided = 0
group by o.encounter_id, o.creator, date(o.date_created);

drop temporary table if exists temp_other_modifier_names;
create temporary table temp_other_modifier_names (creator int(11), user_name varchar(50), index (creator));
insert into temp_other_modifier_names (creator)
select distinct creator from temp_other_modifier_obs;
update temp_other_modifier_names n
inner join users u on u.user_id = n.creator
set n.user_name = ifnull(u.username, u.system_id);

drop temporary table if exists temp_other_modifiers;
create temporary table temp_other_modifiers
select m.encounter_id, GROUP_CONCAT(distinct n.user_name order by n.user_name separator ', ') "other_modifiers", GROUP_CONCAT(distinct m.date_modified order by m.date_modified separator ', ') "dates_modified" 
from temp_other_modifier_obs m
inner join temp_other_modifier_names n on n.creator = m.creator
group by m.encounter_id;

update temp_all_encounters t
inner join temp_other_modifiers m on m.encounter_id = t.encounter_id 
set t.users_modified = m.other_modifiers,
	t.dates_modified = m.dates_modified;

select 
concat(@partition,"-",encounter_id) as encounter_id,
concat(@partition,"-",patient_id)  as patient_id,
concat(@partition,"-",visit_id)  as visit_id,
emr_id,
encounter_type,
encounter_type_uuid,
encounter_location,
provider,
provider_role,
encounter_datetime,
datetime_entered,
user_entered,
users_modified,
dates_modified,
age_at_encounter,
disposition,
next_appt_date,
retrospective,
entry_lag_hours,
new_patient,
index_asc,
index_desc
from temp_all_encounters;
