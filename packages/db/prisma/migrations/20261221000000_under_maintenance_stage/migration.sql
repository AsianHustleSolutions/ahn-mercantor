-- A post-launch maintenance stage between DEPLOYED_LIVE and COMPLETED.
ALTER TYPE "ProjectStage" ADD VALUE 'UNDER_MAINTENANCE' BEFORE 'COMPLETED';
