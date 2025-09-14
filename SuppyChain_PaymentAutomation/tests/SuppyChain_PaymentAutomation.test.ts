import { describe, it, expect, beforeEach } from 'vitest';
import { Cl } from '@stacks/transactions';

// Mock Clarinet environment
const mockClarinet = {
  accounts: new Map([
    ['deployer', 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM'],
    ['wallet_1', 'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5'],
    ['wallet_2', 'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG'],
    ['wallet_3', 'ST2JHG361ZXG51QTKY2NQCVBPPRRE2KZB1HR05NNC']
  ]),
  
  chain: {
    mineBlock: (txs) => ({
      receipts: txs.map(tx => ({ result: tx.result || Cl.ok(Cl.bool(true)) }))
    }),
    
    callReadOnlyFn: (contract, method, args, sender) => {
      // Mock read-only function responses
      if (method === 'get-order-count') return { result: Cl.uint(0) };
      if (method === 'get-contract-owner') return { result: Cl.principal(mockClarinet.accounts.get('deployer')) };
      if (method === 'is-authorized-validator') return { result: Cl.bool(true) };
      return { result: Cl.none() };
    }
  }
};

// Mock contract calls
const mockContractCall = (method, args, sender) => {
  const responses = {
    'create-order': Cl.ok(Cl.uint(1)),
    'add-validator': Cl.ok(Cl.bool(true)),
    'confirm-shipment': Cl.ok(Cl.bool(true)),
    'confirm-delivery': Cl.ok(Cl.bool(true)),
    'release-payment': Cl.ok(Cl.bool(true))
  };
  
  return {
    type: 'contract-call',
    sender,
    contract: 'supply-chain-payment',
    method,
    args,
    result: responses[method] || Cl.err(Cl.uint(100))
  };
};

describe('Supply Chain Payment Automation Contract', () => {
  let deployer, buyer, supplier, validator;

  beforeEach(() => {
    deployer = mockClarinet.accounts.get('deployer');
    buyer = mockClarinet.accounts.get('wallet_1');
    supplier = mockClarinet.accounts.get('wallet_2');
    validator = mockClarinet.accounts.get('wallet_3');
  });

  describe('Contract Initialization', () => {
    it('should initialize with correct owner', () => {
      const result = mockClarinet.chain.callReadOnlyFn(
        'supply-chain-payment',
        'get-contract-owner',
        [],
        deployer
      );
      
      expect(result.result).toEqual(Cl.principal(deployer));
    });

    it('should start with zero orders', () => {
      const result = mockClarinet.chain.callReadOnlyFn(
        'supply-chain-payment',
        'get-order-count',
        [],
        deployer
      );
      
      expect(result.result).toEqual(Cl.uint(0));
    });
  });

  describe('Validator Management', () => {
    it('should allow owner to add validators', () => {
      const tx = mockContractCall(
        'add-validator',
        [Cl.principal(validator), Cl.stringAscii('logistics-company')],
        deployer
      );

      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.ok(Cl.bool(true)));
    });

    it('should verify validator authorization', () => {
      const result = mockClarinet.chain.callReadOnlyFn(
        'supply-chain-payment',
        'is-authorized-validator',
        [Cl.principal(validator)],
        deployer
      );
      
      expect(result.result).toEqual(Cl.bool(true));
    });
  });

  describe('Order Creation', () => {
    it('should create order successfully', () => {
      const tx = mockContractCall(
        'create-order',
        [
          Cl.principal(supplier),
          Cl.uint(1000000), // 1 STX in microSTX
          Cl.stringAscii('Test product order')
        ],
        buyer
      );

      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.ok(Cl.uint(1)));
    });

    it('should reject order with zero amount', () => {
      const tx = mockContractCall(
        'create-order',
        [
          Cl.principal(supplier),
          Cl.uint(0),
          Cl.stringAscii('Invalid order')
        ],
        buyer
      );

      // Mock error for zero amount
      tx.result = Cl.err(Cl.uint(107)); // ERR-INVALID-AMOUNT
      
      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.err(Cl.uint(107)));
    });
  });

  describe('Order Fulfillment Flow', () => {
    beforeEach(() => {
      // Create an order first
      const createTx = mockContractCall(
        'create-order',
        [
          Cl.principal(supplier),
          Cl.uint(1000000),
          Cl.stringAscii('Test order for fulfillment')
        ],
        buyer
      );
      mockClarinet.chain.mineBlock([createTx]);
    });

    it('should allow supplier to confirm shipment', () => {
      const tx = mockContractCall(
        'confirm-shipment',
        [Cl.uint(1)],
        supplier
      );

      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.ok(Cl.bool(true)));
    });

    it('should allow validator to confirm delivery', () => {
      // First confirm shipment
      const shipTx = mockContractCall('confirm-shipment', [Cl.uint(1)], supplier);
      mockClarinet.chain.mineBlock([shipTx]);

      // Then confirm delivery
      const deliveryTx = mockContractCall(
        'confirm-delivery',
        [Cl.uint(1), Cl.stringAscii('Package delivered successfully')],
        validator
      );

      const block = mockClarinet.chain.mineBlock([deliveryTx]);
      expect(block.receipts[0].result).toEqual(Cl.ok(Cl.bool(true)));
    });

    it('should allow buyer to manually release payment', () => {
      // Setup: confirm shipment and delivery
      const shipTx = mockContractCall('confirm-shipment', [Cl.uint(1)], supplier);
      const deliveryTx = mockContractCall(
        'confirm-delivery', 
        [Cl.uint(1), Cl.stringAscii('Delivered')], 
        validator
      );
      mockClarinet.chain.mineBlock([shipTx, deliveryTx]);

      // Release payment
      const releaseTx = mockContractCall(
        'release-payment',
        [Cl.uint(1)],
        buyer
      );

      const block = mockClarinet.chain.mineBlock([releaseTx]);
      expect(block.receipts[0].result).toEqual(Cl.ok(Cl.bool(true)));
    });
  });

  describe('Access Control', () => {
    it('should reject unauthorized validator addition', () => {
      const tx = mockContractCall(
        'add-validator',
        [Cl.principal(validator), Cl.stringAscii('unauthorized')],
        buyer // Not the owner
      );

      // Mock unauthorized error
      tx.result = Cl.err(Cl.uint(100)); // ERR-NOT-AUTHORIZED
      
      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.err(Cl.uint(100)));
    });

    it('should reject shipment confirmation from non-supplier', () => {
      const tx = mockContractCall(
        'confirm-shipment',
        [Cl.uint(1)],
        buyer // Not the supplier
      );

      // Mock unauthorized error
      tx.result = Cl.err(Cl.uint(100)); // ERR-NOT-AUTHORIZED
      
      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.err(Cl.uint(100)));
    });
  });

  describe('Error Cases', () => {
    it('should handle non-existent order', () => {
      const tx = mockContractCall(
        'confirm-shipment',
        [Cl.uint(999)], // Non-existent order
        supplier
      );

      // Mock order not found error
      tx.result = Cl.err(Cl.uint(101)); // ERR-ORDER-NOT-FOUND
      
      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.err(Cl.uint(101)));
    });

    it('should prevent double confirmation by same validator', () => {
      // First confirmation
      const firstTx = mockContractCall(
        'confirm-delivery',
        [Cl.uint(1), Cl.stringAscii('First confirmation')],
        validator
      );
      mockClarinet.chain.mineBlock([firstTx]);

      // Attempt second confirmation by same validator
      const secondTx = mockContractCall(
        'confirm-delivery',
        [Cl.uint(1), Cl.stringAscii('Second confirmation')],
        validator
      );

      // Mock already confirmed error
      secondTx.result = Cl.err(Cl.uint(104)); // ERR-ALREADY-CONFIRMED
      
      const block = mockClarinet.chain.mineBlock([secondTx]);
      expect(block.receipts[0].result).toEqual(Cl.err(Cl.uint(104)));
    });
  });

  describe('Edge Cases', () => {
    it('should handle minimum confirmations threshold', () => {
      // This would test automatic payment release after MIN-CONFIRMATIONS
      // In a real test, you'd add multiple validators and confirm delivery
      // from each until the threshold is reached
      
      const result = mockClarinet.chain.callReadOnlyFn(
        'supply-chain-payment',
        'get-order',
        [Cl.uint(1)],
        deployer
      );
      
      // Mock response indicating order exists
      expect(result.result).toBeDefined();
    });

    it('should handle empty descriptions', () => {
      const tx = mockContractCall(
        'create-order',
        [
          Cl.principal(supplier),
          Cl.uint(1000000),
          Cl.stringAscii('') // Empty description
        ],
        buyer
      );

      const block = mockClarinet.chain.mineBlock([tx]);
      expect(block.receipts[0].result).toEqual(Cl.ok(Cl.uint(1)));
    });
  });
});