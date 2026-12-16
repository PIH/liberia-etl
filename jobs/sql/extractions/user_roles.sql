SET sql_safe_updates = 0;

DROP TEMPORARY TABLE IF EXISTS temp_user_roles;

CREATE TEMPORARY TABLE temp_user_roles (
    user_id             int,
    username            varchar(50),
    first_name          varchar(50),
    last_name           varchar(50),
    role_type           varchar(50),
    role_value          varchar(255),
    account_enabled     bit,
    created_date        datetime,
    created_by          varchar(50),
    last_login_date     datetime,
    num_logins_recorded int,
    person_id           int,
    person_name_id      int,
    provider_role_id    int
);

INSERT INTO temp_user_roles(user_id, role_type, role_value)
SELECT      ur.user_id, 'Application Role', substring_index(ur.role, 'Application Role: ', -1)
FROM        user_role ur
WHERE       ur.role like 'Application Role: %'
;

INSERT INTO temp_user_roles(user_id, role_type, role_value)
SELECT      ur.user_id, 'Privilege Level', substring_index(ur.role, 'Privilege Level: ', -1)
FROM        user_role ur
WHERE       ur.role like 'Privilege Level: %'
;

INSERT INTO temp_user_roles(user_id, role_type, role_value)
SELECT      ur.user_id, 'Privilege Level', ur.role
FROM        user_role ur
WHERE       ur.role not like 'Application Role: %' and ur.role not like 'Privilege Level: %'
;

INSERT INTO temp_user_roles(user_id, role_type, provider_role_id)
SELECT      u.user_id, 'Provider Type', p.provider_role_id
FROM        provider p
INNER JOIN  users u on u.person_id = p.person_id
;

-- provider_role_name() stays: it reads provider_role or providermanagement_provider_role, whichever exists,
-- which a join can't choose; it runs once per role
DROP TEMPORARY TABLE IF EXISTS temp_user_roles_role_names;
CREATE TEMPORARY TABLE temp_user_roles_role_names (provider_role_id int primary key, provider_role varchar(255));
INSERT INTO temp_user_roles_role_names (provider_role_id)
SELECT DISTINCT provider_role_id FROM temp_user_roles WHERE provider_role_id is not null;
UPDATE temp_user_roles_role_names r SET r.provider_role = provider_role_name(r.provider_role_id);

create index temp_user_roles_ri on temp_user_roles(provider_role_id);
UPDATE temp_user_roles ur
INNER JOIN temp_user_roles_role_names r on r.provider_role_id = ur.provider_role_id
SET ur.role_value = r.provider_role;

-- usernames as username() (username, else system_id), joined rather than looked up per row (P6)
UPDATE temp_user_roles ur
INNER JOIN users u on ur.user_id = u.user_id
LEFT OUTER JOIN users c on c.user_id = u.creator
SET
    ur.username = ifnull(u.username, u.system_id),
    ur.person_id = u.person_id,
    ur.account_enabled = if(u.retired, false, true),
    ur.created_date = u.date_created,
    ur.created_by = ifnull(c.username, c.system_id)
;

-- first and last name: the person's preferred, latest non-voided name, as person_given_name() and
-- person_family_name() pick it, from an indexed copy of the names (P6)
create index temp_user_roles_pi on temp_user_roles(person_id);
DROP TEMPORARY TABLE IF EXISTS temp_user_roles_names;
CREATE TEMPORARY TABLE temp_user_roles_names (index (person_id, preferred, date_created, person_name_id))
SELECT pn.person_id, pn.preferred, pn.date_created, pn.person_name_id
FROM person_name pn
WHERE pn.voided = 0
AND pn.person_id in (select person_id from temp_user_roles);

UPDATE temp_user_roles ur
SET ur.person_name_id =
    (select n.person_name_id from temp_user_roles_names n
     where n.person_id = ur.person_id
     order by n.preferred desc, n.date_created desc, n.person_name_id desc limit 1);

UPDATE temp_user_roles ur
INNER JOIN person_name pn on pn.person_name_id = ur.person_name_id
SET ur.first_name = pn.given_name,
    ur.last_name = pn.family_name;

-- last login and number of logins, as user_latest_login() and user_num_logins(), in one grouped pass (P6)
create index temp_user_roles_ui on temp_user_roles(user_id);
UPDATE temp_user_roles ur SET ur.num_logins_recorded = 0;
UPDATE temp_user_roles ur
INNER JOIN (SELECT user_id, max(event_datetime) AS last_login_date, count(*) AS num_logins
    FROM authentication_event_log
    WHERE event_type = 'LOGIN_SUCCEEDED'
    GROUP BY user_id) l ON l.user_id = ur.user_id
SET ur.last_login_date = l.last_login_date,
    ur.num_logins_recorded = l.num_logins;

ALTER TABLE temp_user_roles DROP COLUMN user_id, DROP COLUMN person_id, DROP COLUMN person_name_id, DROP COLUMN provider_role_id;

-- Select all out of table
SELECT * FROM temp_user_roles;