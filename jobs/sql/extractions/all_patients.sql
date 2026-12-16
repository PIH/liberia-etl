-- --------------- Variables ----------------------------
set @partition = '${partitionNum}';
set @locale = 'en';

DROP TABLE IF EXISTS temp_patients;
CREATE TEMPORARY TABLE  temp_patients
(emr_id                              varchar(50),   
patient_id                          int,           
mothers_first_name                  VARCHAR(255),  
country                             VARCHAR(255),  
registration_encounter_id           int(11),       
district                            VARCHAR(255),  
county                              VARCHAR(255),  
settlement                          VARCHAR(255), 
street_address                      VARCHAR(255), 
full_address                        text,         
telephone_number                    VARCHAR(255),  
civil_status                        VARCHAR(255),  
occupation                          VARCHAR(255),  
reg_location                        varchar(50),   
reg_location_id                     int(11),       
registration_date                   date,          
registration_entry_date             datetime,      
creator                             int(11),       
user_entered                        varchar(50),   
first_encounter_date                date,          
last_encounter_date                 date,          
name                                varchar(50),   
family_name                         varchar(50),   
birthdate                           date,          
birthdate_estimated                 bit,           
gender                              varchar(2),    
dead                                bit,           
death_date                          date,          
cause_of_death_concept_id           int(11),       
cause_of_death                      varchar(100),  
last_modified_patient               datetime,      
last_modified_datetime              datetime,      
last_modified_person_datetime       datetime,      
last_modified_name_datetime         datetime,      
last_modified_address_datetime      datetime,      
last_modified_attributes_datetime   datetime,      
last_modified_obs_datetime          datetime,     
last_modified_registration_datetime datetime,     
patient_uuid                        varchar(38),  
patient_url                         text          
);

-- load all patients
insert into temp_patients (patient_id,last_modified_patient) 
select patient_id,COALESCE(date_changed, date_created) from patient p where p.voided = 0;
create index temp_patients_pi on temp_patients(patient_id);


-- person info
update temp_patients t
inner join person p on p.person_id = t.patient_id
set t.gender = p.gender,
	t.birthdate = p.birthdate,
	t.birthdate_estimated = p.birthdate_estimated,
	t.dead = p.dead,
	t.death_date = p.death_date,
	t.cause_of_death_concept_id = p.cause_of_death,
	t.last_modified_person_datetime = COALESCE(date_changed,date_created),
    t.patient_uuid = p.uuid;

update temp_patients t 
set t.cause_of_death = concept_name(cause_of_death_concept_id, @locale);

-- name and address: each patient's preferred, latest non-voided name and address, picked once (P4)
drop temporary table if exists temp_patient_name_address;
create temporary table temp_patient_name_address
(patient_id        int,
 person_name_id    int,
 person_address_id int,
 index (patient_id));

insert into temp_patient_name_address (patient_id, person_name_id, person_address_id)
select t.patient_id,
	(select n2.person_name_id from person_name n2
	where n2.person_id = t.patient_id
	and n2.voided = 0
	order by preferred desc, date_created desc, n2.person_name_id desc limit 1),
	(select a2.person_address_id from person_address a2
	where a2.person_id = t.patient_id
	and a2.voided = 0
	order by preferred desc, date_created desc, a2.person_address_id desc limit 1)
from temp_patients t;

-- name info
update temp_patients t
inner join temp_patient_name_address na on na.patient_id = t.patient_id
inner join person_name n on n.person_name_id = na.person_name_id
set t.name = n.given_name,
	t.family_name = n.family_name,
	t.last_modified_name_datetime = COALESCE(n.date_changed,n.date_created);

-- address info
update temp_patients t
inner join temp_patient_name_address na on na.patient_id = t.patient_id
inner join person_address a on a.person_address_id = na.person_address_id
set t.country = a.country,
	t.county = a.state_province,
	t.settlement = a.city_village,
	t.district = a.county_district ,
	t.street_address = a.address1,
	t.last_modified_address_datetime = COALESCE(a.date_changed,a.date_created);

update temp_patients t
set full_address = 
	CONCAT_WS(', ',
    NULLIF(TRIM(street_address), ''), 
    NULLIF(TRIM(county), ''),
    NULLIF(TRIM(district), ''),
    NULLIF(TRIM(settlement), ''),    
    NULLIF(TRIM(country), ''));

-- identifiers
-- emr_id: each patient's preferred, latest non-voided primary identifier, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6, P7)
set @primary_emr_id = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id);
drop temporary table if exists temp_patient_identifier;
create temporary table temp_patient_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_patients t on t.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_patients t
set t.emr_id =
	(select i.identifier from temp_patient_identifier i
	where i.patient_id = t.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

select person_attribute_type_id into @telephone from person_attribute_type where name = 'Telephone Number' ;
select person_attribute_type_id into @motherName from person_attribute_type where name = 'First Name of Mother' ;
-- person attributes: each patient's latest (date_created, then id) non-voided value of the type, as
-- person_attribute_value() picks it, from an indexed copy of the attributes (P6)
drop temporary table if exists temp_patient_attribute;
create temporary table temp_patient_attribute (index (person_id, person_attribute_type_id, date_created, person_attribute_id))
select a.person_id, a.person_attribute_type_id, a.date_created, a.person_attribute_id, a.value
from person_attribute a
where a.voided = 0
and a.person_attribute_type_id in (@telephone, @motherName);

update temp_patients t
set t.telephone_number =
	(select a.value from temp_patient_attribute a
	where a.person_id = t.patient_id
	and a.person_attribute_type_id = @telephone
	order by a.date_created desc, a.person_attribute_id desc limit 1);

update temp_patients t
set t.mothers_first_name =
	(select a.value from temp_patient_attribute a
	where a.person_id = t.patient_id
	and a.person_attribute_type_id = @motherName
	order by a.date_created desc, a.person_attribute_id desc limit 1);
update temp_patients t
inner join (select person_id, max(COALESCE(date_changed,date_created)) as last_modified
	from person_attribute a
	where a.voided = 0
	and a.person_attribute_type_id in (@telephone, @motherName)
	group by person_id) a on a.person_id = t.patient_id
set t.last_modified_attributes_datetime = a.last_modified;

-- registration encounter
-- the latest (by encounter_datetime, then encounter_id) non-voided 'Patient Registration' encounter, as latestEnc(), grouped once (P6)
update temp_patients t
inner join
	(select e.patient_id, max(e.encounter_id) as encounter_id
	from encounter e
	inner join encounter_type et on et.encounter_type_id = e.encounter_type and et.name = 'Patient Registration'
	inner join
		(select e2.patient_id, max(e2.encounter_datetime) as latest_datetime
		from encounter e2
		inner join encounter_type et2 on et2.encounter_type_id = e2.encounter_type and et2.name = 'Patient Registration'
		where e2.voided = 0
		group by e2.patient_id) l on l.patient_id = e.patient_id and l.latest_datetime = e.encounter_datetime
	where e.voided = 0
	group by e.patient_id) r on r.patient_id = t.patient_id
set t.registration_encounter_id = r.encounter_id;
create index temp_patients_pri on temp_patients(registration_encounter_id); 

-- registration encounter fields
update temp_patients t 
inner join encounter e on e.encounter_id = t.registration_encounter_id
set t.reg_location_id = e.location_id,
	t.registration_entry_date = e.date_created,
	t.registration_date = e.encounter_datetime,
	t.creator = e.creator,
    t.last_modified_registration_datetime = e.date_changed;

create index temp_patients_rli on temp_patients(reg_location_id);
update temp_patients t
inner join location l on l.location_id = t.reg_location_id
set t.reg_location = l.name;
-- update user entered
drop temporary table if exists user_names;
create temporary table user_names
(user_id  int(11),
 user_name varchar(511));

insert into user_names(user_id)
select distinct creator from temp_patients;

-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists user_names_candidate;
create temporary table user_names_candidate (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select user_id from user_names);
update user_names c
set c.user_name =
	(select n.user_name from user_names_candidate n
	where n.user_id = c.user_id
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

create index user_names_ui on user_names(user_id);
create index temp_patients_c on temp_patients(creator);

update temp_patients t 
inner join user_names u on t.creator = u.user_id
set t.user_entered = u.user_name;

-- create temp table for obs
DROP TEMPORARY TABLE IF EXISTS temp_obs;
create temporary table temp_obs
select o.obs_id, o.obs_group_id, o.voided, o.encounter_id, o.person_id, o.concept_id, o.value_coded, 
       o.value_text, o.date_created
from obs o
inner join temp_patients t on t.registration_encounter_id = o.encounter_id
where o.voided = 0;

create index temp_obs_ei on temp_obs(encounter_id);
create index temp_obs_c1 on temp_obs(encounter_id, concept_id);

-- registration obs
set @civilStatus = concept_from_mapping('PIH','1054');
set @occupation = concept_from_mapping('PIH','1304');

-- each question's latest answer in the encounter (highest obs_id), not the alphabetically last name
DROP TEMPORARY TABLE IF EXISTS temp_obs_latest;
CREATE TEMPORARY TABLE temp_obs_latest (obs_id int primary key)
select max(obs_id) as obs_id
from temp_obs
where concept_id in (@civilStatus, @occupation)
group by encounter_id, concept_id;

DROP TABLE IF EXISTS temp_obs_collated;
CREATE TEMPORARY TABLE temp_obs_collated AS
select encounter_id,
max(case when concept_id = @civilStatus and l.obs_id is not null then concept_name(value_coded,@locale) end) "civil_status",
max(case when concept_id = @occupation and l.obs_id is not null then concept_name(value_coded,@locale) end) "occupation",
max(o.date_created) "last_modified_obs_datetime"
from temp_obs o 
inner join temp_patients t on t.registration_encounter_id = o.encounter_id
left outer join temp_obs_latest l on l.obs_id = o.obs_id
where o.voided = 0 
group by encounter_id;

create index temp_obs_collated_ei on temp_obs_collated(encounter_id);

update temp_patients t 
inner join temp_obs_collated o on o.encounter_id = t.registration_encounter_id
set t.civil_status = o.civil_status,
	t.occupation = o.occupation,
	t.last_modified_obs_datetime = o.last_modified_obs_datetime;

-- first/latest encounter
-- non-voided encounters only, grouped once (P6)
update temp_patients t
inner join (select patient_id, min(encounter_datetime) as first_datetime, max(encounter_datetime) as last_datetime
	from encounter
	where voided = 0
	group by patient_id) e on e.patient_id = t.patient_id
set t.first_encounter_date = e.first_datetime,
	t.last_encounter_date = e.last_datetime;

-- set last modified datetime to most recent of all the changes
update temp_patients t set last_modified_datetime =
	greatest(ifnull(last_modified_person_datetime,last_modified_patient),
			ifnull(last_modified_name_datetime,last_modified_patient),
			ifnull(last_modified_address_datetime,last_modified_patient),
			ifnull(last_modified_attributes_datetime,last_modified_patient),
			ifnull(last_modified_obs_datetime,last_modified_patient),
            ifnull(last_modified_registration_datetime,last_modified_patient),			
			last_modified_patient);

-- patient url: looked up once, not for each patient (P7)
set @host_url = SUBSTRING_INDEX(global_property_value('host.url',null), "/", 3);
update temp_patients t 
set patient_url = @host_url;

-- final select
SELECT 
emr_id,
concat(@partition,"-",patient_id)  patient_id,
mothers_first_name,
country,
county,
district,
settlement,
street_address,
full_address,
telephone_number,
civil_status,
occupation,
reg_location,
registration_date,
registration_entry_date,
user_entered,
first_encounter_date,
last_encounter_date,
name,
family_name,
birthdate,
birthdate_estimated,
gender,
dead,
death_date,
cause_of_death,
last_modified_datetime,
patient_uuid,
patient_url
FROM temp_patients;
