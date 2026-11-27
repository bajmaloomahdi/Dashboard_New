-- Restrict iteration counting to the current workflow instance. This avoids
-- reading locked step rows of other instances during task completion.
IF NOT EXISTS (
    SELECT 1
    FROM sys.indexes AS i
    JOIN sys.index_columns AS ic
      ON ic.object_id = i.object_id AND ic.index_id = i.index_id
    WHERE i.object_id = OBJECT_ID(N'dbo.WorkflowStepInstances', N'U')
      AND i.name = N'IX_WorkflowStepInstances_Instance'
      AND i.type = 2
      AND i.is_disabled = 0
      AND i.is_hypothetical = 0
      AND i.has_filter = 0
      AND ic.key_ordinal = 1
      AND COL_NAME(ic.object_id, ic.column_id) = N'InstanceID'
)
    THROW 51000, N'The WorkflowStepInstances index on InstanceID is required by this patch.', 1;
GO

CREATE OR ALTER PROCEDURE dbo.sp_Wf_CountStepIterations
    @InstanceID BIGINT,
    @StepID     INT
AS
BEGIN
    SET NOCOUNT ON;

    -- Advance can hold message-detail locks. Limit the read to this instance's
    -- index range so it never waits on a step belonging to another workflow.
    SELECT COUNT(*) AS Iterations
    FROM dbo.WorkflowStepInstances
        WITH (FORCESEEK (IX_WorkflowStepInstances_Instance (InstanceID)))
    WHERE InstanceID = @InstanceID AND StepID = @StepID;
END
GO
