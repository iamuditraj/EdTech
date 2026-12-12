BEGIN;

-- ============================================================================
-- 1. TYPES & TABLES (8 Tables Total)
-- ============================================================================
CREATE TYPE progress_status AS ENUM ('in_progress', 'completed');

CREATE TABLE schools (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    name VARCHAR(255) NOT NULL UNIQUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT chk_schools_name_nonempty CHECK (btrim(name) <> '')
);

CREATE TABLE classes (
    id INT PRIMARY KEY,
    name VARCHAR(255) NOT NULL UNIQUE,
    CONSTRAINT chk_classes_id_positive CHECK (id > 0),
    CONSTRAINT chk_classes_name_nonempty CHECK (btrim(name) <> '')
);

CREATE TABLE platform_admins (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    username VARCHAR(255) NOT NULL UNIQUE,
    password_hash VARCHAR(255) NOT NULL,
    CONSTRAINT chk_platform_admins_username_nonempty CHECK (btrim(username) <> ''),
    CONSTRAINT chk_platform_admins_password_hash_nonempty CHECK (btrim(password_hash) <> '')
);

CREATE TABLE subscriptions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    school_id UUID NOT NULL REFERENCES schools(id) ON DELETE RESTRICT,
    class_id INT NOT NULL REFERENCES classes(id) ON DELETE RESTRICT,
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    total_seats INT NOT NULL,
    CONSTRAINT uq_subscriptions_school_class UNIQUE (school_id, class_id),
    CONSTRAINT chk_subscriptions_date_range CHECK (end_date >= start_date),
    CONSTRAINT chk_subscriptions_total_seats CHECK (total_seats > 0)
);

CREATE TABLE videos (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    class_id INT NOT NULL REFERENCES classes(id) ON DELETE RESTRICT,
    lecture_number INT NOT NULL,
    title VARCHAR(255) NOT NULL,
    video_url TEXT NOT NULL,
    total_duration_seconds INT NOT NULL,
    completion_threshold_pct NUMERIC(5, 2) NOT NULL,
    notes_url TEXT,
    mcqs JSONB NOT NULL DEFAULT '[]',
    CONSTRAINT uq_videos_id_class UNIQUE (id, class_id),
    CONSTRAINT uq_videos_class_lecture_number UNIQUE (class_id, lecture_number),
    CONSTRAINT chk_videos_lecture_number CHECK (lecture_number > 0),
    CONSTRAINT chk_videos_duration CHECK (total_duration_seconds > 0),
    CONSTRAINT chk_videos_completion_threshold CHECK (completion_threshold_pct BETWEEN 1 AND 100),
    CONSTRAINT chk_videos_title_nonempty CHECK (btrim(title) <> ''),
    CONSTRAINT chk_videos_video_url_nonempty CHECK (btrim(video_url) <> ''),
    CONSTRAINT chk_videos_notes_url_nonempty CHECK (notes_url IS NULL OR btrim(notes_url) <> ''),
    CONSTRAINT chk_videos_notes_url_scheme CHECK (notes_url IS NULL OR notes_url ~* '^https?://'),
    CONSTRAINT chk_videos_mcqs_array CHECK (jsonb_typeof(mcqs) = 'array')
);

CREATE TABLE teachers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    school_id UUID NOT NULL,
    class_id INT NOT NULL,
    full_name VARCHAR(255) NOT NULL,
    username VARCHAR(255) NOT NULL,
    password_hash VARCHAR(255) NOT NULL,
    CONSTRAINT fk_teachers_subscription FOREIGN KEY (school_id, class_id)
        REFERENCES subscriptions (school_id, class_id) ON DELETE RESTRICT,
    CONSTRAINT uq_teachers_school_username UNIQUE (school_id, username),
    CONSTRAINT uq_teachers_school_class UNIQUE (school_id, class_id),
    CONSTRAINT chk_teachers_full_name_nonempty CHECK (btrim(full_name) <> ''),
    CONSTRAINT chk_teachers_username_nonempty CHECK (btrim(username) <> ''),
    CONSTRAINT chk_teachers_password_hash_nonempty CHECK (btrim(password_hash) <> '')
);

CREATE TABLE students (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    school_id UUID NOT NULL,
    class_id INT NOT NULL,
    registration_number VARCHAR(255) NOT NULL,
    dob DATE NOT NULL,
    full_name VARCHAR(255) NOT NULL,
    CONSTRAINT fk_students_subscription FOREIGN KEY (school_id, class_id)
        REFERENCES subscriptions (school_id, class_id) ON DELETE RESTRICT,
    CONSTRAINT uq_students_school_reg_num UNIQUE (school_id, registration_number),
    CONSTRAINT uq_students_id_school_class UNIQUE (id, school_id, class_id),
    CONSTRAINT chk_students_registration_number_nonempty CHECK (btrim(registration_number) <> ''),
    CONSTRAINT chk_students_full_name_nonempty CHECK (btrim(full_name) <> '')
);

CREATE TABLE video_progress (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    school_id UUID NOT NULL,
    class_id INT NOT NULL,
    student_id UUID NOT NULL,
    video_id UUID NOT NULL,
    status progress_status NOT NULL DEFAULT 'in_progress',
    watch_duration_seconds INT NOT NULL DEFAULT 0,
    last_position_seconds INT NOT NULL DEFAULT 0,
    quiz_score INT,
    quiz_total INT,
    quiz_answers JSONB,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT uq_video_progress_student_video UNIQUE (student_id, video_id),
    CONSTRAINT fk_video_progress_student FOREIGN KEY (student_id, school_id, class_id)
        REFERENCES students (id, school_id, class_id) ON DELETE CASCADE,
    CONSTRAINT fk_video_progress_video FOREIGN KEY (video_id, class_id)
        REFERENCES videos (id, class_id) ON DELETE CASCADE,
    CONSTRAINT chk_video_progress_watch_duration CHECK (watch_duration_seconds >= 0),
    CONSTRAINT chk_video_progress_last_position CHECK (last_position_seconds >= 0),
    CONSTRAINT chk_video_progress_quiz_state CHECK (
        (quiz_score IS NULL AND quiz_total IS NULL AND quiz_answers IS NULL)
        OR (
            quiz_score IS NOT NULL
            AND quiz_total IS NOT NULL
            AND quiz_answers IS NOT NULL
            AND quiz_total > 0
            AND quiz_score BETWEEN 0 AND quiz_total
            AND jsonb_typeof(quiz_answers) = 'array'
        )
    )
);

-- uq_videos_class_lecture_number covers class_id lookups; no separate idx_videos_class_id needed
CREATE INDEX idx_students_school_class ON students(school_id, class_id);
CREATE INDEX idx_video_progress_video_id ON video_progress(video_id);
CREATE INDEX idx_video_progress_school_class ON video_progress(school_id, class_id);

-- ============================================================================
-- 2. CREATE ROLES (Idempotent for server-level roles; no password in source)
-- ============================================================================
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'auth_role') THEN
        CREATE ROLE auth_role NOLOGIN BYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'admin_role') THEN
        CREATE ROLE admin_role NOLOGIN BYPASSRLS;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'teacher_role') THEN
        CREATE ROLE teacher_role NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'student_role') THEN
        CREATE ROLE student_role NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'app_connector') THEN
        CREATE ROLE app_connector WITH LOGIN NOINHERIT;
    END IF;
END
$$;

-- ============================================================================
-- 3. TABLE PRIVILEGES (GRANTS)
-- ============================================================================
-- Base schema access for all roles
GRANT USAGE ON SCHEMA public TO auth_role, admin_role, teacher_role, student_role, app_connector;

-- Enable role switching for the connection pool
GRANT auth_role, admin_role, teacher_role, student_role TO app_connector;

-- auth_role: Strictly read-only for login validation
GRANT SELECT ON platform_admins, teachers, students, subscriptions, schools, classes TO auth_role;

-- admin_role: Full CRUD access bypassing RLS
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO admin_role;

-- teacher_role: Read-only access to necessary tables
GRANT SELECT ON schools, classes, videos, teachers, students, video_progress TO teacher_role;

-- student_role: Read-only access to necessary tables + progress & quiz updates
GRANT SELECT ON schools, classes, videos, students, video_progress TO student_role;
GRANT INSERT ON video_progress TO student_role;
GRANT UPDATE (status, watch_duration_seconds, last_position_seconds, updated_at, quiz_score, quiz_total, quiz_answers)
    ON video_progress TO student_role;

-- ============================================================================
-- 4. ENABLE & FORCE ROW LEVEL SECURITY
-- ============================================================================
ALTER TABLE videos ENABLE ROW LEVEL SECURITY;
ALTER TABLE videos FORCE ROW LEVEL SECURITY;

ALTER TABLE teachers ENABLE ROW LEVEL SECURITY;
ALTER TABLE teachers FORCE ROW LEVEL SECURITY;

ALTER TABLE students ENABLE ROW LEVEL SECURITY;
ALTER TABLE students FORCE ROW LEVEL SECURITY;

ALTER TABLE video_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE video_progress FORCE ROW LEVEL SECURITY;

-- ============================================================================
-- 5. RLS POLICIES (With NULLIF connection pool fix applied)
-- ============================================================================
CREATE POLICY teacher_self_read ON teachers
    FOR SELECT TO teacher_role
    USING (
        id = NULLIF(current_setting('app.user_id', true), '')::uuid
        AND school_id = NULLIF(current_setting('app.school_id', true), '')::uuid
        AND class_id = NULLIF(current_setting('app.class_id', true), '')::int
    );

CREATE POLICY student_self_read ON students
    FOR SELECT TO student_role
    USING (
        id = NULLIF(current_setting('app.user_id', true), '')::uuid
        AND school_id = NULLIF(current_setting('app.school_id', true), '')::uuid
        AND class_id = NULLIF(current_setting('app.class_id', true), '')::int
    );

CREATE POLICY teacher_read_class_roster ON students
    FOR SELECT TO teacher_role
    USING (
        school_id = NULLIF(current_setting('app.school_id', true), '')::uuid
        AND class_id = NULLIF(current_setting('app.class_id', true), '')::int
    );

CREATE POLICY videos_class_read ON videos
    FOR SELECT TO teacher_role, student_role
    USING (
        class_id = NULLIF(current_setting('app.class_id', true), '')::int
    );

CREATE POLICY teacher_read_class_progress ON video_progress
    FOR SELECT TO teacher_role
    USING (
        school_id = NULLIF(current_setting('app.school_id', true), '')::uuid
        AND class_id = NULLIF(current_setting('app.class_id', true), '')::int
    );

CREATE POLICY student_manage_own_progress ON video_progress
    FOR ALL TO student_role
    USING (
        student_id = NULLIF(current_setting('app.user_id', true), '')::uuid
        AND school_id = NULLIF(current_setting('app.school_id', true), '')::uuid
        AND class_id = NULLIF(current_setting('app.class_id', true), '')::int
    )
    WITH CHECK (
        student_id = NULLIF(current_setting('app.user_id', true), '')::uuid
        AND school_id = NULLIF(current_setting('app.school_id', true), '')::uuid
        AND class_id = NULLIF(current_setting('app.class_id', true), '')::int
    );

COMMIT;