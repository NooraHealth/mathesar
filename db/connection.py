import psycopg
from psycopg.rows import dict_row
from uuid import uuid4


def exec_msar_func(conn, func_name, *args):
    """
    Execute an msar function using a psycopg (3) connection.

    Args:
        conn: a psycopg connection or cursor
        func_name: The unqualified msar_function name (danger; not sanitized)
        *args: The list of parameters to pass
    """
    # Returns a cursor
    return conn.execute(
        f"SELECT msar.{func_name}({','.join(['%s'] * len(args))})", args
    )


def exec_msar_func_server_cursor(conn, func_name, *args):
    """
    Execute an msar function using a psycopg (3) connection and a server cursor.

    Args:
        conn: a psycopg connection or cursor
        func_name: The unqualified msar_function name (danger; not sanitized)
        *args: The list of parameters to pass

    Note:
        The server cursor must be properly closed during usage.
        Use the pattern:
            with connection.exec_msar_func_server_cursor(...) as cursor:
            ...
        since the with statement automatically closes the cursor.
    """
    server_cursor = conn.cursor(name=str(uuid4()))
    return server_cursor.execute(
        f"SELECT msar.{func_name}({','.join(['%s'] * len(args))})", args
    )


def select_from_msar_func(conn, func_name, *args):
    """
    Select all records from an msar function using a psycopg (3) connection.

    Args:
        conn: a psycopg connection
        func_name: The unqualified msar_function name (danger; not sanitized)
        *args: The list of parameters to pass
    """
    cursor = conn.execute(
        f"SELECT * FROM msar.{func_name}({','.join(['%s'] * len(args))})", args
    )
    cursor.row_factory = dict_row
    return cursor.fetchall()


def load_file_with_conn(conn, file_handle):
    """Run an SQL script from a file, using psycopg."""
    conn.execute(file_handle.read())


def mathesar_connection(*args, **kwargs):
    """
    All Mathesar psycopg connections should use this function. It adds an
    application_name to each connection (prepending any previously-set
    application name). This is visible in the `pg_stat_activity` table,
    useful for debugging (and perhaps required by some DBAs).
    """
    kwargs.update(application_name="Mathesar " + kwargs.get("application_name", ""))
    return psycopg.connect(*args, **kwargs)


def set_audit_identity(conn, actor, actor_id=None):
    """
    Record who is acting on this connection, for database audit triggers.

    Noora Health addition. Sets the session settings `mathesar.user` and
    `mathesar.user_id`, which the triggers in `noora/audit/audit.sql` read
    with `current_setting('mathesar.user', true)`. Mathesar opens a new
    connection for each request, so the settings last for that request.

    The settings are committed straight away, so later code on the same
    connection can still switch `autocommit` on, and a rollback of the
    caller's work doesn't clear them.

    Args:
        conn: a psycopg connection that hasn't been used yet.
        actor: text that identifies the actor, such as a username.
        actor_id: the actor's numeric ID, if there is one.
    """
    conn.execute(
        "SELECT set_config('mathesar.user', %s, false),"
        " set_config('mathesar.user_id', %s, false)",
        (actor, '' if actor_id is None else str(actor_id)),
    )
    conn.commit()
    return conn
