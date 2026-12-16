SET @locale = GLOBAL_PROPERTY_VALUE('default_locale', 'en');
SET @partition = '${partitionNum}';

-- Drop and create temporary table
DROP TEMPORARY TABLE IF EXISTS temp_all_programs;

CREATE TEMPORARY TABLE temp_all_programs (
	patient_program_id    INT,
    patient_id            INT,
    emr_id                VARCHAR(50),
    program_name          VARCHAR(50),
    date_enrolled         DATE,
    date_completed        DATE,
    program_outcome_concept_id INT(11),
    program_outcome       VARCHAR(255),
    creator               INT(11),
    user_entered          TEXT,
    index_asc             INT,
    index_desc            INT
);

-- Insert program data
INSERT INTO temp_all_programs (
	patient_program_id,
    patient_id,
    program_name,
    date_enrolled,
    date_completed,
    program_outcome_concept_id,
    creator
)
SELECT 
    pp.patient_program_id,
	pp.patient_id,
    p.name AS program_name,
    pp.date_enrolled,
    pp.date_completed,
    pp.outcome_concept_id,
    pp.creator
FROM 
    patient_program pp
    LEFT JOIN program p ON pp.program_id = p.program_id
WHERE 
    pp.voided = 0;

create index temp_all_programs_pi on temp_all_programs(patient_id);
create index temp_all_programs_ci on temp_all_programs(creator);

-- emr_id: each patient's preferred, latest non-voided primary identifier, as patient_identifier() picks it.
-- The identifiers are copied once, then picked per patient from the indexed copy (P6, P7)
set @primary_emr_id = metadata_uuid('org.openmrs.module.emrapi', 'emr.primaryIdentifierType');
set @emr_id_type = (select patient_identifier_type_id from patient_identifier_type where uuid = @primary_emr_id);
drop temporary table if exists temp_programs_emr_id;
create temporary table temp_programs_emr_id (patient_id int primary key, emr_id varchar(50));
insert into temp_programs_emr_id (patient_id)
select distinct patient_id from temp_all_programs;

drop temporary table if exists temp_programs_identifier;
create temporary table temp_programs_identifier (index (patient_id, preferred, date_created, patient_identifier_id))
select i.patient_id, i.preferred, i.date_created, i.patient_identifier_id, i.identifier
from patient_identifier i
inner join temp_programs_emr_id p on p.patient_id = i.patient_id
where i.identifier_type = @emr_id_type
and i.voided = 0;

update temp_programs_emr_id p
set p.emr_id =
	(select i.identifier from temp_programs_identifier i
	where i.patient_id = p.patient_id
	order by i.preferred desc, i.date_created desc, i.patient_identifier_id desc limit 1);

update temp_all_programs t
inner join temp_programs_emr_id p on p.patient_id = t.patient_id
set t.emr_id = p.emr_id;

UPDATE temp_all_programs ap 
set program_outcome = concept_name(program_outcome_concept_id, @locale);

-- user entered, looked up once per user (P6)
drop temporary table if exists temp_programs_creator;
create temporary table temp_programs_creator (creator int, user_entered text, index (creator));
insert into temp_programs_creator (creator)
select distinct creator from temp_all_programs;
-- each user's preferred, latest non-voided name, as person_name_of_user() picks it: the users' names copied
-- once, then picked per user from the indexed copy (P6)
drop temporary table if exists temp_programs_creator_name;
create temporary table temp_programs_creator_name (index (user_id, preferred, date_created, person_name_id))
select u.user_id, pn.preferred, pn.date_created, pn.person_name_id, concat(pn.given_name, ' ', pn.family_name) as user_name
from users u
inner join person_name pn on pn.person_id = u.person_id and pn.voided = 0
where u.user_id in (select creator from temp_programs_creator);
update temp_programs_creator c
set c.user_entered =
	(select n.user_name from temp_programs_creator_name n
	where n.user_id = c.creator
	order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

UPDATE temp_all_programs ap
inner join temp_programs_creator c on c.creator = ap.creator
set ap.user_entered = c.user_entered;


-- Final output
SELECT 
    CONCAT(@partition, "-", patient_program_id) AS patient_program_id,
    CONCAT(@partition, "-", patient_id) AS patient_id,
    emr_id,
    program_name,
    date_enrolled,
    date_completed,
    program_outcome,
    user_entered,
    index_asc,
    index_desc
FROM 
    temp_all_programs;
