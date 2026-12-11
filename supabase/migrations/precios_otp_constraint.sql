ALTER TABLE otp_approvers DROP CONSTRAINT otp_approvers_criterion_check;
ALTER TABLE otp_approvers ADD CONSTRAINT otp_approvers_criterion_check CHECK (criterion IN ('void','pedido_credito','devolucion','precio'));
INSERT INTO otp_approvers (target_user_id, criterion, account_id)
SELECT target_user_id, 'precio', account_id FROM otp_approvers WHERE criterion = 'pedido_credito' ON CONFLICT DO NOTHING
